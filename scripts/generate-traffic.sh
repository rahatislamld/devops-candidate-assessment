#!/usr/bin/env bash
# Usage: generate-traffic.sh [seconds] [errors]
# Pass "errors" as the second argument to mix in 500 responses.
set -euo pipefail

URL=${URL:-http://localhost:8080}
end=$((SECONDS + ${1:-120}))

while ((SECONDS < end)); do
  curl -s -o /dev/null "$URL/" || true
  curl -s -o /dev/null "$URL/health" || true
  if [[ ${2:-} == errors ]]; then
    curl -s -o /dev/null "$URL/debug/error" || true
  fi
  sleep 0.2
done
echo "Traffic finished"
