#!/usr/bin/env bash
# Zero-downtime rolling update and rollback. Run from the repository root.
set -euo pipefail

URL=${URL:-http://localhost:8088}
K="kubectl -n devops"
log=$(mktemp)

run() {
  echo
  echo "\$ $*"
  "$@"
}

traffic() {
  while true; do
    curl -s -o /dev/null --max-time 2 -w '%{http_code}\n' "$URL/health" >>"$log" || true
    sleep 0.2
  done
}

run $K rollout status deployment/devops-api --timeout=120s
run curl -s "$URL/"
echo

traffic &
traffic_pid=$!
trap 'kill "$traffic_pid" 2>/dev/null || true' EXIT

run $K set image deployment/devops-api api=devops-app:2.0.0
run $K annotate deployment/devops-api kubernetes.io/change-cause="update to 2.0.0" --overwrite
run $K rollout status deployment/devops-api --timeout=120s
sleep 8
run curl -s "$URL/"
echo

run $K rollout history deployment/devops-api
run $K rollout undo deployment/devops-api
run $K rollout status deployment/devops-api --timeout=120s
sleep 8
run curl -s "$URL/"
echo
run $K get pods,hpa

kill "$traffic_pid"
total=$(wc -l <"$log")
failed=$(grep -vc '^200$' "$log" || true)
echo
echo "Requests sent during update and rollback: $total, failed: $failed"
rm -f "$log"
