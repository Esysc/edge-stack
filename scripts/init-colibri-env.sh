#!/usr/bin/env bash
# Generate stacks/colibri/.env with a random JWT secret and admin password.
#
#   ./scripts/init-colibri-env.sh                 interactive
#   ./scripts/init-colibri-env.sh --yes           no prompts; random password
#   EDGE_DOMAIN=example.com ./scripts/init-colibri-env.sh --yes
#   ./scripts/init-colibri-env.sh --force         overwrite an existing .env
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT/stacks/colibri/.env"

ASSUME_YES=0
FORCE=0
for arg in "$@"; do
    case "$arg" in
        -y|--yes|--no-input|--non-interactive) ASSUME_YES=1 ;;
        --force) FORCE=1 ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
    esac
done

if [ -f "$TARGET" ] && [ "$FORCE" != 1 ]; then
    echo "$TARGET already exists (use --force to overwrite)" >&2
    exit 1
fi

prompt() {
    local label="$1" default="$2" value=""
    if [ "$ASSUME_YES" = 1 ] || [ ! -t 0 ]; then
        printf '%s\n' "$default"
        return
    fi
    read -r -p "$label [$default]: " value
    printf '%s\n' "${value:-$default}"
}

# Default the domain from the existing unsloth stack when present.
DEFAULT_DOMAIN="${EDGE_DOMAIN:-}"
if [ -z "$DEFAULT_DOMAIN" ] && [ -f "$ROOT/stacks/unsloth/.env" ]; then
    DEFAULT_DOMAIN="$(grep -E '^DOMAIN=' "$ROOT/stacks/unsloth/.env" | head -1 | cut -d= -f2-)"
fi
DEFAULT_DOMAIN="${DEFAULT_DOMAIN:-example.com}"

# One MFA identity across both stacks: reuse unsloth's JWT secret and bootstrap
# admin unless the caller overrides them.
SHARED_ENV="$ROOT/stacks/unsloth/.env"
shared_val() { [ -f "$SHARED_ENV" ] && grep -E "^$1=" "$SHARED_ENV" | head -1 | cut -d= -f2- || true; }
[ -n "${JWT_SECRET:-}" ] || JWT_SECRET="$(shared_val JWT_SECRET)"
[ -n "${ADMIN_USERNAME:-}" ] || ADMIN_USERNAME="$(shared_val ADMIN_USERNAME)"
[ -n "${ADMIN_PASSWORD:-}" ] || ADMIN_PASSWORD="$(shared_val ADMIN_PASSWORD)"
[ -n "${ADMIN_EMAIL:-}" ] || ADMIN_EMAIL="$(shared_val ADMIN_EMAIL)"

COLIBRI_HOST="${COLIBRI_HOST:-$(prompt 'Public host (the apex)' "$DEFAULT_DOMAIN")}"
ACME_EMAIL="${ACME_EMAIL:-$(prompt 'ACME email' "admin@$COLIBRI_HOST")}"
ADMIN_USERNAME="${ADMIN_USERNAME:-$(prompt 'Portal admin username' admin)}"
ADMIN_EMAIL="${ADMIN_EMAIL:-$(prompt 'Portal admin email' "admin@$COLIBRI_HOST")}"

GENERATED_PASSWORD=0
if [ -z "${ADMIN_PASSWORD:-}" ]; then
    if [ "$ASSUME_YES" = 1 ] || [ ! -t 0 ]; then
        ADMIN_PASSWORD="$(openssl rand -hex 18)"
        GENERATED_PASSWORD=1
    else
        while :; do
            read -r -s -p "Portal admin password (empty = generate): " p1; echo
            if [ -z "$p1" ]; then
                ADMIN_PASSWORD="$(openssl rand -hex 18)"
                GENERATED_PASSWORD=1
                break
            fi
            read -r -s -p "Repeat password: " p2; echo
            if [ "$p1" = "$p2" ]; then
                ADMIN_PASSWORD="$p1"
                break
            fi
            echo "passwords do not match, try again"
        done
    fi
fi

JWT_SECRET="${JWT_SECRET:-$(openssl rand -hex 32)}"
SMTP_HOST="${SMTP_HOST:-127.0.0.1}"
SMTP_PORT="${SMTP_PORT:-1025}"
SMTP_FROM="${SMTP_FROM:-colibri@$COLIBRI_HOST}"

umask 077
cat > "$TARGET" <<EOF
COLIBRI_HOST=$COLIBRI_HOST
ACME_EMAIL=$ACME_EMAIL

COLIBRI_UI_UPSTREAM=127.0.0.1:8790
COLIBRI_READY_TIMEOUT=120
WAIT_FOR_APP=1

ADMIN_USERNAME=$ADMIN_USERNAME
ADMIN_PASSWORD=$ADMIN_PASSWORD
ADMIN_EMAIL=$ADMIN_EMAIL
JWT_SECRET=$JWT_SECRET

SMTP_HOST=$SMTP_HOST
SMTP_PORT=$SMTP_PORT
SMTP_FROM=$SMTP_FROM

# Strata local-inference API (proxied at /strata/v1)
STRATA_UPSTREAM=127.0.0.1:10001
EOF
chmod 600 "$TARGET"

echo "wrote $TARGET"
echo "  UI:      https://$COLIBRI_HOST/"
echo "  API:     https://$COLIBRI_HOST/v1"
[ "$GENERATED_PASSWORD" = 1 ] && echo "  admin:   $ADMIN_USERNAME / $ADMIN_PASSWORD  (change after first login)"
echo
echo "next: ./run.sh up colibri --yes"
