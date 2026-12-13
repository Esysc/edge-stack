#!/usr/bin/env bash
# Smoke-test the public API edge. Usage: ./curl-example.sh [api-host]
set -euo pipefail
HOST="${1:-api.colibri.example.com}"
KEY="${COLIBRI_API_KEY:-$(cat "$HOME/.config/colibri/api-key" 2>/dev/null || true)}"
[ -n "$KEY" ] || { echo "set COLIBRI_API_KEY or ~/.config/colibri/api-key" >&2; exit 1; }

echo "== /v1/models without a key (expect 401)"
curl -s -o /dev/null -w '%{http_code}\n' "https://$HOST/v1/models"

echo "== /v1/models with the key (expect 200)"
curl -s -H "Authorization: Bearer $KEY" "https://$HOST/v1/models"

echo
echo "== one short completion"
curl -s -X POST "https://$HOST/v1/chat/completions" \
    -H "Authorization: Bearer $KEY" \
    -H 'Content-Type: application/json' \
    -d '{"model":"qwen4-35b-a3b-colibri","messages":[{"role":"user","content":"Reply with exactly: ok"}],"max_tokens":8}'
echo
