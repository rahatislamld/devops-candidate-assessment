#!/usr/bin/env bash
# Runs on the EC2 instance. Usage: deploy.sh IMAGE REGION LOG_GROUP [HEALTH_PATH]
set -euo pipefail

IMAGE=$1
REGION=$2
LOG_GROUP=$3
HEALTH_PATH=${4:-/health}
NAME=devops-api
export HOME="${HOME:-/root}"

previous=$(docker inspect --format '{{.Config.Image}}' "$NAME" 2>/dev/null || true)

aws ecr get-login-password --region "$REGION" |
  docker login --username AWS --password-stdin "${IMAGE%%/*}"
docker pull "$IMAGE"

start() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker run -d --name "$NAME" \
    --restart unless-stopped --init \
    --security-opt no-new-privileges:true --cap-drop ALL \
    --memory 256m --cpus 0.5 --pids-limit 100 \
    -p 8080:8000 -e ENVIRONMENT=production \
    --log-driver awslogs \
    --log-opt awslogs-region="$REGION" \
    --log-opt awslogs-group="$LOG_GROUP" \
    --log-opt awslogs-stream="$NAME" \
    "$1"
}

healthy() {
  for _ in $(seq 1 20); do
    if curl -fsS --max-time 3 "http://127.0.0.1:8080$1"; then
      echo
      return 0
    fi
    sleep 3
  done
  return 1
}

if start "$IMAGE" && healthy "$HEALTH_PATH"; then
  echo "DEPLOY OK: $IMAGE"
  exit 0
fi

echo "DEPLOY FAILED: $IMAGE"
docker logs --tail 50 "$NAME" || true

if [[ -z "$previous" ]]; then
  docker rm -f "$NAME" || true
  echo "No previous image to roll back to"
  exit 1
fi

echo "ROLLING BACK to $previous"
if start "$previous" && healthy /health; then
  echo "ROLLBACK OK: $previous"
else
  echo "ROLLBACK FAILED"
fi
exit 1
