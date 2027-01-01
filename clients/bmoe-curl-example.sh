#!/usr/bin/env bash
# Smoke-test the BigMoeOnEdge public API edge. Usage: ./bmoe-curl-example.sh [api-host]
set -euo pipefail
HOST="${1:-YOUR-HOST}"
KEY="${BMOE_API_KEY:-$(cat "/data/bmoe/api-key" 2>/dev/null || true)}"
[ -n "$KEY" ] || { echo "set BMOE_API_KEY or create /data/bmoe/api-key" >&2; exit 1; }

echo "== /v1/models without a key (expect 401)"
curl -s -o /dev/null -w '%{http_code}\n' "https://$HOST/v1/models"

echo "== /v1/models with the key (expect 200; empty list until a model is loaded)"
curl -s -H "Authorization: Bearer $KEY" "https://$HOST/v1/models"

echo
echo "== one short completion (only works with a loaded model)"
curl -s -X POST "https://$HOST/v1/chat/completions" \
    -H "Authorization: Bearer $KEY" \
    -H 'Content-Type: application/json' \
    -d '{"model":"local","messages":[{"role":"user","content":"Reply with exactly: ok"}],"max_tokens":8}'
echo
