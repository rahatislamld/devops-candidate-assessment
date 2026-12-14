# DevOps Candidate Assessment

A FastAPI service with `/`, `/health` and `/metrics`. See [CI/CD](docs/CICD.md) and [Terraform](terraform/README.md).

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

## Rollout and rollback output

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

Prometheus, Grafana, Loki, Alloy, Node Exporter and cAdvisor run next to the app.

```bash
cp .env.example .env    # then set your own Grafana password
docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d --build
bash scripts/generate-traffic.sh 300 errors
```

Grafana is at http://localhost:3000 and the app at http://localhost:8080. Dashboards and data sources are provisioned from `monitoring/`. Alert state is under Alerting > Alert rules; Alertmanager sends notifications to Discord; put the webhook URL in `monitoring/alertmanager/discord_url` (ignored by git).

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
