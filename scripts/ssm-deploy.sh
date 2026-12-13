#!/usr/bin/env bash
# Runs on the GitHub runner: sends deploy.sh to EC2 through SSM and waits.
set -euo pipefail

: "${IMAGE:?}" "${INSTANCE_ID:?}" "${AWS_REGION:?}" "${LOG_GROUP:?}" "${HEALTH_PATH:?}"

script=$(base64 -w0 "$(dirname "$0")/deploy.sh")
params=$(jq -n \
  --arg write "echo $script | base64 -d > /root/deploy.sh" \
  --arg run "bash /root/deploy.sh '$IMAGE' '$AWS_REGION' '$LOG_GROUP' '$HEALTH_PATH'" \
  '{commands: [$write, $run], executionTimeout: ["600"]}')

id=$(aws ssm send-command \
  --instance-ids "$INSTANCE_ID" \
  --document-name AWS-RunShellScript \
  --parameters "$params" \
  --query Command.CommandId --output text)
echo "SSM command: $id"

status=Pending
for _ in $(seq 1 140); do
  sleep 5
  status=$(aws ssm get-command-invocation --command-id "$id" \
    --instance-id "$INSTANCE_ID" --query Status --output text 2>/dev/null || echo Pending)
  case $status in
    Pending | InProgress | Delayed) ;;
    *) break ;;
  esac
done

for field in StandardOutputContent StandardErrorContent; do
  aws ssm get-command-invocation --command-id "$id" \
    --instance-id "$INSTANCE_ID" --query "$field" --output text || true
done

echo "Final status: $status"
[[ $status == Success ]]
