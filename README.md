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
