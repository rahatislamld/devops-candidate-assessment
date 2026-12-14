# DevOps Candidate Assessment

A small FastAPI service, taken from source code to a tested, scanned, deployed and monitored state.

| Endpoint | Purpose |
|---|---|
| `GET /` | Message, status and version |
| `GET /health` | Liveness and readiness check |
| `GET /metrics` | Prometheus metrics: request count, error count, latency histogram |

Contents: [Architecture](#architecture) · [Prerequisites](#prerequisites) · [Run locally](#run-locally) · [Tests](#tests) · [Terraform](#terraform) · [CI/CD](#cicd) · [Kubernetes](#kubernetes-k3d) · [Observability](#observability) · [Health script](#system-health-script) · [Design decisions](#design-decisions) · [Deployment and rollback](#deployment-and-rollback-strategy) · [Security](#security-considerations) · [Cost](#aws-cost-estimate) · [Improvements](#what-i-would-improve-with-more-time)

## Architecture

### Release pipeline

```mermaid
flowchart LR
  dev["Code commit"] --> pr["Pull request"]
  pr --> ci["CI: ruff, pytest, hadolint, ShellCheck, Trivy"]
  ci --> main["Merge to main"]
  main --> build["CI again, then build amd64 and arm64"]
  build -->|"GitHub OIDC"| ecr["Amazon ECR"]
  ecr --> ssm["SSM Run Command"]
  ssm --> ec2["EC2: Docker container on port 8080"]
  ec2 --> smoke{"/health passes?"}
  smoke -->|"yes"| done["Release complete"]
  smoke -->|"no"| back["Restart previous image"]
  ec2 --> cw["CloudWatch Logs"]
```

### Kubernetes deployment flow

```mermaid
flowchart LR
  img["docker build"] --> imp["k3d image import"]
  imp --> apply["kubectl apply -k k8s/"]
  apply --> dep["Deployment: rolling update"]
  user["Client"] --> ing["Traefik Ingress"] --> svc["Service"] --> pods["2 to 5 pods"]
  dep --> pods
  cfg["ConfigMap and Secret"] --> pods
  hpa["HPA on CPU"] --> dep
```

### Observability

```mermaid
flowchart LR
  app["App"] -->|"/metrics"| prom["Prometheus"]
  node["Node Exporter: host"] --> prom
  cad["cAdvisor: containers"] --> prom
  app -->|"JSON logs"| alloy["Grafana Alloy"]
  others["Other containers"] -->|"logs"| alloy
  alloy --> loki["Loki"]
  prom --> graf["Grafana"]
  loki --> graf
  prom -->|"alerts"| am["Alertmanager"] --> discord["Discord"]
```

## Prerequisites

| For | Needed |
|---|---|
| App and monitoring | Linux, Docker Engine 25+ with Compose v2, `curl`, ports 8080 and 3000 free |
| Tests | Python 3.11 with `venv` |
| Kubernetes | `k3d`, `kubectl` |
| AWS | Terraform 1.10+, AWS CLI v2 with credentials, an AWS account |
| Lint (optional) | `shellcheck`, `hadolint` |

The monitoring stack needs a Linux host, because Node Exporter uses the host network.

## Run locally

```bash
git clone https://github.com/rahatislamld/devops-candidate-assessment
cd devops-candidate-assessment
```

**App only**

```bash
docker compose up -d --build
curl http://localhost:8080/health
```

**App and observability stack**

```bash
cp .env.example .env      # change the Grafana password
export COMPOSE_FILE=docker-compose.yml:docker-compose.monitoring.yml
docker compose up -d --build
docker compose ps
bash scripts/generate-traffic.sh 300 errors
```

| What | Where |
|---|---|
| App | http://localhost:8080 |
| Grafana (login from `.env`) | http://localhost:3000 |
| Dashboards | Grafana > Dashboards: Application, Host, Containers |
| Logs | Grafana > Explore > Loki: `{service="api"}` |
| Alert state | Grafana > Alerting > Alert rules |
| Prometheus (from the Docker host only) | http://172.31.250.10:9090 |

Discord notifications are optional: put a webhook URL in `monitoring/alertmanager/discord_url`, which git ignores. If the Node target is down and `ufw` is active, run `sudo ufw allow from 172.31.250.0/24 to any port 9100 proto tcp`.

Stop everything with `docker compose down`.

**Image size:** 193MB (`docker images devops-assessment:v1`).

## Tests

```bash
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
ruff check app tests
python -m pytest --cov=app --cov-report=term-missing
```

## Terraform

`terraform/bootstrap` creates the state bucket and the GitHub OIDC provider. `terraform/environments/staging` and `production` call the same module.

**1. Bootstrap, once per AWS account**

```bash
cd terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars   # set a globally unique bucket_name
terraform init && terraform apply
terraform output
cd ../..
```

**2. Set your own values**

- In `terraform/environments/<env>/backend.tf`, replace `bucket` with your bucket name.
- In `terraform.tfvars`, set `app_ingress_cidr` (your public IP with `/32`), `github_repository` and `github_oidc_provider_arn`.
- For production, also set `github_oidc_repo_subject` if your repository uses OIDC subjects with numeric IDs (Settings > Actions > OIDC). Otherwise remove the line.

**3. Apply**

```bash
cd terraform/environments/production
cp terraform.tfvars.example terraform.tfvars   # then edit it
terraform init
terraform plan
terraform apply
terraform output
```

Run `terraform destroy` in each environment when finished, and bootstrap last. The state bucket and ECR repositories must be empty before they can be deleted.

## CI/CD

Pull requests run the checks. A push to `main` builds, pushes and deploys to production. Set these repository **variables** (no secrets are needed):

| Variable | Terraform output |
|---|---|
| `AWS_REGION` | the region, for example `ap-southeast-1` |
| `AWS_ROLE_ARN_PRODUCTION` | `github_actions_role_arn` |
| `ECR_REPOSITORY_PRODUCTION` | `ecr_repository_name` |
| `EC2_INSTANCE_ID_PRODUCTION` | `instance_id` |

More detail: [docs/CICD.md](docs/CICD.md).

## Kubernetes (k3d)

k3d is used because it ships with an ingress controller (Traefik) and metrics-server.

### Deploy

```bash
k3d cluster create devops -p "8088:80@loadbalancer"
docker build --build-arg VERSION=1.0.0 -t devops-app:1.0.0 .
docker build --build-arg VERSION=2.0.0 -t devops-app:2.0.0 .
k3d image import devops-app:1.0.0 devops-app:2.0.0 -c devops
echo "API_KEY=$(openssl rand -hex 16)" > k8s/secret.env
kubectl apply -k k8s/
kubectl -n devops rollout status deployment/devops-api
curl http://localhost:8088/health
```

Without the ingress: `kubectl -n devops port-forward svc/devops-api 8000:80`.

### Secrets
`k8s/secret.env` is ignored by git; only `secret.env.example` is committed. Kustomize turns the file into a Secret at apply time. The app does not read `API_KEY` yet; it shows how a sensitive value would be passed in. A Kubernetes Secret is only base64 encoded, so production needs an external secret store.

### Zero downtime
`maxUnavailable: 0` keeps both old pods until a new one is ready, and a 5 second `preStop` sleep lets traffic drain before shutdown.

```bash
bash scripts/k8s-demo.sh | tee docs/k8s-rollout-output.txt
```

### Moving to production on EKS
- **Ingress:** AWS Load Balancer Controller creating an ALB, with TLS certificates from ACM.
- **Secrets:** AWS Secrets Manager synced by External Secrets Operator, with KMS encryption for Kubernetes Secrets.
- **Node autoscaling:** Karpenter or Cluster Autoscaler, alongside the HPA for pods.
- **IAM:** IAM Roles for Service Accounts or EKS Pod Identity, so each workload gets only its own permissions.
- **Availability:** nodes across several availability zones, topology spread constraints and a PodDisruptionBudget.
- **Images:** pulled from ECR and deployed by immutable tag or digest.

### Rollout and rollback output

```text

$ kubectl -n devops rollout status deployment/devops-api --timeout=120s
deployment "devops-api" successfully rolled out

$ curl -s http://localhost:8088/
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}

$ kubectl -n devops set image deployment/devops-api api=devops-app:2.0.0
deployment.apps/devops-api image updated

$ kubectl -n devops annotate deployment/devops-api kubernetes.io/change-cause=update to 2.0.0 --overwrite
deployment.apps/devops-api annotated

$ kubectl -n devops rollout status deployment/devops-api --timeout=120s
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
deployment "devops-api" successfully rolled out

$ curl -s http://localhost:8088/
{"message":"Hello from DevOps Task!","status":"running","version":"2.0.0"}

$ kubectl -n devops rollout history deployment/devops-api
deployment.apps/devops-api 
REVISION  CHANGE-CAUSE
1         <none>
2         update to 2.0.0


$ kubectl -n devops rollout undo deployment/devops-api
deployment.apps/devops-api rolled back

$ kubectl -n devops rollout status deployment/devops-api --timeout=120s
Waiting for deployment "devops-api" rollout to finish: 0 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-api" rollout to finish: 1 old replicas are pending termination...
deployment "devops-api" successfully rolled out

$ curl -s http://localhost:8088/
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}

$ kubectl -n devops get pods,hpa
NAME                              READY   STATUS    RESTARTS   AGE
pod/devops-api-7f9dc9f7f9-cms6x   1/1     Running   0          20s
pod/devops-api-7f9dc9f7f9-tbvgv   1/1     Running   0          32s

NAME                                             REFERENCE               TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/devops-api   Deployment/devops-api   cpu: 8%/70%   2         5         2          2m59s

Requests sent during update and rollback: 287, failed: 0
```

## Observability
### Retention and labels
- Prometheus keeps 15 days and Loki keeps 7 days (168h), enforced by the compactor.
- Loki labels are `container`, `service` and `level`, which have few possible values. `path` and `status_code` are structured metadata: they can be filtered, but they do not create a new stream for every URL a scanner tries.

### Alerts

| Alert | Threshold and duration | Reasoning |
|---|---|---|
| AppInstanceDown | down for 1m | Four missed scrapes is a real outage, while a quick restart is ignored. |
| HighErrorRate | 5xx above 5% for 2m | 4xx is excluded because it is usually a client mistake. Short for a demo-sized service, long enough to skip a single blip. |
| HighLatencyP95 | above 500 ms for 5m | These endpoints normally answer in milliseconds. |
| HostDiskUsageHigh | above 80% for 10m | Leaves time to clean up; disks fill slowly. |
| ContainerMemoryNearLimit | above 90% of limit for 5m | Warns before the kernel kills the container. |

### Access and privileges

Only Grafana (bound to 127.0.0.1) and the app publish ports. The other components use the internal `monitoring` network. Prometheus also joins `scrape-host`, a bridge without outbound NAT, to reach Node Exporter.

| Component | Access | Why, and the risk |
|---|---|---|
| Node Exporter | `/` read-only, host PID and network | Reads real host CPU, disk and network figures. It listens only on the bridge address 172.31.250.1. |
| cAdvisor | privileged, `/dev/kmsg`, read-only `/`, `/sys`, `/var/run`, Docker and disk directories | Reads cgroups and container metadata, and detects out-of-memory events. Privileged mode gives it near-root access. |
| Alloy | Docker socket | Discovers containers and reads their logs. The `:ro` flag does not limit the Docker API, so this is effectively root access; a socket proxy would reduce it. |

### An error spike appears. How do I find the cause?
1. On the **Application** dashboard, note when the 5xx ratio rose and whether request rate or latency changed with it.
2. Read the log panel below, which shows the same time range. Drag across the spike to zoom in.
3. In Explore (Loki), filter further: `{service="api", level="ERROR"} | status_code="500"`, then narrow by `| path="/debug/error"`.
4. Check the **Containers** and **Host** dashboards for memory near its limit, CPU saturation or a full disk at that time.
5. If the spike starts at a deploy, roll back; otherwise fix the failing path shown in the logs and confirm the ratio returns to zero.

### Dashboards
**Application dashboard**

![Application dashboard](docs/screenshots/grafana-dashboard1.png)

**Host dashboard**

![Host dashboard](docs/screenshots/Grafana-dashboard2.png)

**Containers dashboard**

![Containers dashboard](docs/screenshots/Grafana-dashboard3.png)

## Evidence

**alert firing**

![alert firing](docs/screenshots/alert-firing.png)

**app root**

![app root](docs/screenshots/app_root.png)

**aws terraform infra**

![aws terraform infra](docs/screenshots/aws-terraform_infra.png)

**aws ECR terraform**

![aws ECR terraform](docs/screenshots/aws_ECR_terraform.png)

**cadvisor metrics**

![cadvisor metrics](docs/screenshots/cadvisor-metrics.png)

**clusterinfo**

![clusterinfo](docs/screenshots/clusterinfo.png)

**discord alert**

![discord alert](docs/screenshots/discord-alert.png)

**github action1**

![github action1](docs/screenshots/github_action1.png)

**github action3**

![github action3](docs/screenshots/github_action3.png)

**github action4**

![github action4](docs/screenshots/github_action4.png)

**github action 2**

![github action 2](docs/screenshots/github_action_2.png)

**Grafana alert**

![Grafana alert](docs/screenshots/Grafana-alert.png)

**health check**

![health check](docs/screenshots/health_check.png)

**k8s grafana alerts**

![k8s grafana alerts](docs/screenshots/k8s-grafana-alerts.png)

**k8s ingress health**

![k8s ingress health](docs/screenshots/k8s-ingress-health.png)

**k8s metrics**

![k8s metrics](docs/screenshots/k8s-metrics.png)

**k8s rollback zero failed**

![k8s rollback zero failed](docs/screenshots/k8s-rollback-zero-failed.png)

**k8s rolling update**

![k8s rolling update](docs/screenshots/k8s-rolling-update.png)

**kubernetes hpa**

![kubernetes hpa](docs/screenshots/kubernetes-hpa.png)

**kubernetes resources**

![kubernetes resources](docs/screenshots/kubernetes-resources.png)

**loki error**

![loki error](docs/screenshots/loki-error.png)

**loki info**

![loki info](docs/screenshots/loki-info.png)

**metrics**

![metrics](docs/screenshots/metrics.png)

**observability containers**

![observability containers](docs/screenshots/observability-containers.png)

**production infra terraform**

![production infra terraform](docs/screenshots/production_infra_terraform.png)

**staging infra terraform**

![staging infra terraform](docs/screenshots/staging_infra_terraform.png)

**system health systemd**

![system health systemd](docs/screenshots/system-health-systemd.png)

**system health validation**

![system health validation](docs/screenshots/system-health-validation.png)

## System health script

`scripts/system_health.sh` records CPU, memory, disk, load average and the top 5 processes by memory.

```bash
bash scripts/system_health.sh
bash scripts/system_health.sh --json --disk 80 --cpu 90 --mem 85
bash scripts/system_health.sh --help
```

| Exit code | Meaning |
|---|---|
| 0 | Healthy |
| 1 | A warning threshold is exceeded |
| 2 | A critical threshold is exceeded |
| 3 | Script or usage error |

`[WARNING]` messages are printed to stderr, so `--json` output stays valid. The log rotates at 1 MiB and keeps 5 old files. Only local filesystems are checked, without tmpfs and snap mounts, so a hung network share cannot block the run.

### Run every 5 minutes (systemd)

```bash
sudo install -m 755 scripts/system_health.sh /usr/local/bin/system_health.sh
sudo cp scripts/systemd/system-health.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer
systemctl list-timers system-health.timer
sudo tail -n 1 /var/log/system_health/health_log.txt
```

Cron alternative, using a log path your user can write to:

```cron
*/5 * * * * /usr/local/bin/system_health.sh --json --log "$HOME/health_log.txt" >/dev/null 2>&1
```

## Design decisions

| Decision | Choice | Trade-off |
|---|---|---|
| Base image | `python:3.11-slim-bookworm`, multi-stage, pinned version | Debian slim works with prebuilt Python wheels and is easy to debug. It is larger than Alpine or distroless and does **not** meet the task's minimal-image requirement; see improvements. |
| Alpine vs distroless | Neither yet | Distroless has the smallest attack surface but no shell, which the current start command uses. Alpine is small and has a shell, but musl can force slow source builds. |
| EC2 vs ECS vs EKS | EC2 with Docker | Cheapest and simplest for one small service. ECS would add managed rollouts and health replacement. EKS adds a control plane fee and much more to operate. |
| Local Kubernetes | k3d | Ingress and metrics-server are built in. |
| Deploy access | SSM, not SSH | No open port 22 and no private key in GitHub. |
| Image tags | `sha-<commit>` and `v<VERSION>.<run number>`, immutable | Every image traces to a commit and cannot be overwritten. No `latest`. |
| CI credentials | GitHub OIDC | Short-lived credentials limited to the `main` branch. |
| Secrets | None in git: `.env`, `secret.env` and the webhook file are ignored | Simple for local use. Production should use Secrets Manager. |
| Log labels | `container`, `service`, `level` | Few values, so few streams. `path` and `status_code` are structured metadata. |
| Alerting | Prometheus rules with Alertmanager | Rules are kept as code with the metrics. |

## Deployment and rollback strategy

1. A change goes through a pull request: lint, tests with at least 80% coverage, Dockerfile and shell lint, and a Trivy scan.
2. Merging to `main` repeats the checks, then builds both architectures and pushes to ECR.
3. SSM runs `scripts/deploy.sh` on the instance. It records the running image, pulls the new one, replaces the container and checks `/health`.
4. If the check fails, the previous image is started again and the workflow fails.

The single container is stopped before the new one starts, so an EC2 release has a few seconds of downtime. The Kubernetes rollout does not.

**Manual rollback on EC2.** Preferred: `git revert` the change and merge it, so history matches what runs. Faster, using an earlier image still in ECR:

```bash
aws ssm send-command --instance-ids <instance-id> --document-name AWS-RunShellScript \
  --parameters 'commands=["bash /root/deploy.sh <registry>/<repository>:sha-<commit> ap-southeast-1 /devops-assessment/production"]'
```

ECR keeps the 10 most recent images, so very old releases must be rebuilt.

**Kubernetes:** `kubectl -n devops rollout undo deployment/devops-api`.

## Security considerations

- **Secrets:** no AWS keys or SSH keys are stored. Local secrets are in ignored files.
- **Scanning:** Trivy fails the build on CRITICAL vulnerabilities that have a fix; unfixed ones are not blocking. ECR also scans on push. GitHub Actions are pinned by commit SHA.
- **IAM:** the instance can pull from its own ECR repository, write to its own log group and be managed by SSM. The GitHub role can push to one repository and send commands to one instance. `ssm:GetCommandInvocation` is not limited to a resource.
- **Instance:** IMDSv2 required, encrypted root disk, no SSH rule.
- **Network:** only port 8080 is open inbound, to the CIDR you choose. It is plain HTTP, so it is not suitable for sensitive data. Outbound traffic is open.
- **Containers:** non-root app, dropped capabilities and `no-new-privileges`; Kubernetes also uses a read-only root filesystem.
- **Monitoring:** cAdvisor, Alloy and Node Exporter have powerful host access, described above. Grafana listens on 127.0.0.1 only.
- **Test endpoint:** `/debug/error` returns 404 unless `ENABLE_DEBUG_ENDPOINTS=true`, which only the monitoring Compose file sets.

## AWS cost estimate

Approximate on-demand prices in Singapore (`ap-southeast-1`), before tax and free tier credits.

**This setup (one environment)**

| Item | Per month (USD) |
|---|---|
| 1 x t3.micro | 9.64 |
| Public IPv4 address | 3.65 |
| 12 GB gp3 disk | 1.15 |
| CloudWatch Logs (about 1 GB), ECR (about 1 GB), S3 state | 1.00 |
| **Total** | **about 15** |

**A more resilient production setup**

| Item | Per month (USD) |
|---|---|
| 2 x t3.small in two availability zones | 39 |
| Application Load Balancer, light traffic | 19 to 25 |
| 4 public IPv4 addresses | 15 |
| Disks, logs (about 10 GB) and ECR | 12 |
| **Total** | **about 85 to 90** |

A NAT gateway for private subnets would add roughly 40 or more. Hosting the monitoring stack is not included. Check the AWS Pricing Calculator before relying on these figures.

## What I would improve with more time

- Move to an Alpine or distroless image and report the size difference.
- Have user data start the application container; today it installs Docker and the pipeline starts the app.
- Add HTTPS and a load balancer, and deploy without downtime on AWS.
- Deploy to staging first, with a manual approval before production.
- Pass the OIDC subject setting to the staging environment too.
- Promote the scanned image instead of building it again for release.
- Keep secrets in AWS Secrets Manager and put a proxy in front of the Docker socket.
- Pin Python dependencies with hashes, and add `terraform validate` and Kubernetes manifest checks to CI.

## AI usage

I used an AI assistant (Claude) to help write and review the CI/CD workflows,
configuration, scripts and documentation. I ran and tested the results myself,
and I can explain each part of the submission.
