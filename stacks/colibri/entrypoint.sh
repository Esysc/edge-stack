#!/bin/bash
# Bootstrap the caddy-security admin user on first boot, wait for colibri,
# then run Caddy. Same localdb layout as the unsloth-stack portal.
set -euo pipefail

USER_DB_PATH="/var/lib/caddy/users.json"

if [[ ! -f "$USER_DB_PATH" ]]; then
    echo "Creating the MFA portal admin from the environment..."

    if [[ -z "${ADMIN_USERNAME:-}" || -z "${ADMIN_PASSWORD:-}" || -z "${ADMIN_EMAIL:-}" ]]; then
        echo "ERROR: ADMIN_USERNAME, ADMIN_PASSWORD and ADMIN_EMAIL must be set on first boot."
        exit 1
    fi

    PASSWORD_HASH="$(caddy hash-password --plaintext "$ADMIN_PASSWORD" --algorithm bcrypt)"
    HASH_COST="$(printf '%s' "$PASSWORD_HASH" | cut -d'$' -f3)"
    HASH_COST="${HASH_COST:-10}"

    NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    USER_ID="$(cat /proc/sys/kernel/random/uuid)"
    EMAIL_DOMAIN="${ADMIN_EMAIL##*@}"

    cat > "$USER_DB_PATH" <<ENDJSON
{
  "revision": 1,
  "last_modified": "$NOW",
  "users": [
    {
      "id": "$USER_ID",
      "username": "$ADMIN_USERNAME",
      "email_address": {"address": "$ADMIN_EMAIL", "domain": "$EMAIL_DOMAIN"},
      "email_addresses": [{"address": "$ADMIN_EMAIL", "domain": "$EMAIL_DOMAIN"}],
      "passwords": [
        {
          "purpose": "generic",
          "algorithm": "bcrypt",
          "hash": "$PASSWORD_HASH",
          "cost": $HASH_COST,
          "expired_at": "0001-01-01T00:00:00Z",
          "created_at": "$NOW",
          "disabled_at": "0001-01-01T00:00:00Z"
        }
      ],
      "created": "$NOW",
      "last_modified": "$NOW",
      "roles": [{"name": "admin", "organization": "authp"}]
    }
  ]
}
ENDJSON
    chmod 600 "$USER_DB_PATH"

    echo "Portal admin created: $ADMIN_USERNAME ($ADMIN_EMAIL)"
    echo "Enrol MFA from the portal after the first login."
else
    echo "users.json already exists; keeping it."
fi

# The proxy is useful even if colibri is still loading, so a timeout only warns.
if [[ "${WAIT_FOR_APP:-1}" == "1" ]]; then
    UI_URL="http://${COLIBRI_UI_UPSTREAM:-127.0.0.1:8790}/health"
    TIMEOUT="${COLIBRI_READY_TIMEOUT:-120}"
    echo "Waiting for colibri at ${UI_URL} (up to ${TIMEOUT}s)..."
    start_ts=$(date +%s)
    until curl -sf --max-time 3 "$UI_URL" >/dev/null 2>&1; do
        elapsed=$(( $(date +%s) - start_ts ))
        if (( elapsed >= TIMEOUT )); then
            echo "WARNING: colibri is not reachable after ${TIMEOUT}s; starting the proxy anyway."
            break
        fi
        sleep 2
    done
fi

exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile
