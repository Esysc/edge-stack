#!/usr/bin/env bash
# Lifecycle for the colibri Caddy stack alone. The repo-level ../run.sh is the
# one that switches between colibri and unsloth.
set -euo pipefail
cd "$(dirname "$0")"

case "${1:-}" in
    build)
        docker compose build
        ;;
    start)
        docker compose up -d --build
        docker compose ps
        ;;
    stop)
        docker compose down --remove-orphans
        ;;
    restart)
        docker compose down --remove-orphans
        docker compose up -d --build
        docker compose ps
        ;;
    logs)
        docker compose logs -f --tail=100
        ;;
    status)
        docker compose ps
        ;;
    validate)
        [ -f .env ] || { echo "error: .env missing (run ../../scripts/init-colibri-env.sh)" >&2; exit 1; }
        docker run --rm --env-file .env \
            -v "$PWD/Caddyfile:/etc/caddy/Caddyfile:ro" \
            --entrypoint caddy colibri-caddy:local \
            validate --config /etc/caddy/Caddyfile --adapter caddyfile
        ;;
    *)
        echo "usage: $0 {build|start|stop|restart|logs|status|validate}" >&2
        exit 2
        ;;
esac
