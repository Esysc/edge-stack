#!/usr/bin/env bash
# One entry point for the mutually-exclusive public edges on this host:
#
#   colibri  -> stacks/colibri (dedicated Caddy: MFA UI + Bearer API)
#   unsloth  -> stacks/unsloth (Caddy portal + Studio, started by its own run.sh)
#
# Both stacks bind :80/:443 (network_mode: host), and unsloth Studio and the
# colibri gateway both want :8000, so only one stack runs at a time. `up`
# stops the other stack first, then starts the chosen one.
#
# Usage:
#   ./run.sh                       interactive: choose the stack to expose
#   ./run.sh up [colibri|unsloth]  switch to that stack (stops the other)
#   ./run.sh down [colibri|unsloth|all]
#   ./run.sh status
#   ./run.sh logs [colibri|unsloth]
#
# Options:
#   -y, --yes, --no-input         never prompt; `up` then needs a stack name
#   --no-app                      manage only the Caddy proxy, not the app
#                                 (colibri gateway / unsloth Studio)
#   -h, --help
#
# Environment overrides (or edge.conf next to this script):
#   COLIBRI_DIR, UNSLOTH_DIR, COLI_LAUNCHER, COLIBRI_KEY_FILE,
#   COLIBRI_GATEWAY, COLIBRI_UI, UNSLOTH_HOST, UNSLOTH_PORT

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
[ -f "$ROOT/edge.conf" ] && . "$ROOT/edge.conf"

COLIBRI_DIR="${COLIBRI_DIR:-$ROOT/stacks/colibri}"
if [ -z "${UNSLOTH_DIR:-}" ]; then
    if [ -d "$ROOT/stacks/unsloth" ]; then
        UNSLOTH_DIR="$ROOT/stacks/unsloth"
    elif [ -d "$ROOT/../unsloth-stack" ]; then
        UNSLOTH_DIR="$ROOT/../unsloth-stack"
    else
        UNSLOTH_DIR="/data/repos/unsloth-stack"
    fi
fi
COLI_LAUNCHER="${COLI_LAUNCHER:-/data/repos/colibri/c/coli}"
COLI_ROOT="$(dirname "$(dirname "$COLI_LAUNCHER")")"
COLIBRI_KEY_FILE="${COLIBRI_KEY_FILE:-$HOME/.config/colibri/api-key}"

COLIBRI_GATEWAY="${COLIBRI_GATEWAY:-http://127.0.0.1:8000}"
COLIBRI_UI="${COLIBRI_UI:-http://127.0.0.1:8790}"
UNSLOTH_HOST="${UNSLOTH_HOST:-127.0.0.1}"
UNSLOTH_PORT="${UNSLOTH_PORT:-8000}"

NO_APP=0
ASSUME_YES=0

say()  { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# ---------------------------------------------------------------- helpers

have() { command -v "$1" >/dev/null 2>&1; }

container_running() {
    docker ps --filter "name=^/${1}$" --filter status=running -q 2>/dev/null | grep -q .
}

http_ok() {
    curl -fsS -o /dev/null --max-time "${2:-3}" "$1" >/dev/null 2>&1
}

compose() {
    local dir="$1"; shift
    docker compose -f "$dir/docker-compose.yml" --project-directory "$dir" "$@"
}

busy_ports() {
    ss -ltnH 2>/dev/null | awk '{print $4}' | grep -E ':(80|443)$' || true
}

wait_ports_free() {
    for _ in $(seq 1 30); do
        [ -z "$(busy_ports)" ] && return 0
        sleep 1
    done
    return 1
}

wait_for_edge() {
    # Caddy's entrypoint in the unsloth stack waits for Studio and its logo
    # fetch, so the listener can appear well after `compose up` returns.
    for _ in $(seq 1 60); do
        ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE ':(443)$' && return 0
        sleep 1
    done
    warn "the edge is not listening on :443 yet; check: ./run.sh logs <stack>"
    return 1
}

# ---------------------------------------------------------------- apps

colibri_app_up() {
    [ "$NO_APP" = 1 ] && return 0
    if http_ok "$COLIBRI_GATEWAY/health"; then
        say "  colibri gateway already up"
        return 0
    fi
    [ -x "$COLI_LAUNCHER" ] || die "colibri launcher not found: $COLI_LAUNCHER"
    local key=""
    [ -r "$COLIBRI_KEY_FILE" ] && key="$(cat "$COLIBRI_KEY_FILE")"
    say "  starting colibri gateway..."
    COLI_API_KEY="$key" "$COLI_LAUNCHER" start --background --no-browser
}

colibri_app_down() {
    [ "$NO_APP" = 1 ] && return 0
    http_ok "$COLIBRI_GATEWAY/health" || return 0
    [ -x "$COLI_LAUNCHER" ] || return 0
    say "  stopping colibri gateway..."
    "$COLI_LAUNCHER" stop || warn "colibri stop returned non-zero"
}

unsloth_app_up() {
    [ "$NO_APP" = 1 ] && return 0
    if [ -x "$UNSLOTH_DIR/run.sh" ]; then
        ( cd "$UNSLOTH_DIR" && ./run.sh start )
    else
        warn "no $UNSLOTH_DIR/run.sh; starting only the unsloth Caddy container"
        compose "$UNSLOTH_DIR" up -d
    fi
}

unsloth_app_down() {
    [ "$NO_APP" = 1 ] && return 0
    if [ -x "$UNSLOTH_DIR/run.sh" ]; then
        ( cd "$UNSLOTH_DIR" && ./run.sh stop ) || warn "unsloth stop returned non-zero"
    else
        compose "$UNSLOTH_DIR" down --remove-orphans >/dev/null 2>&1 || true
    fi
}

# ---------------------------------------------------------------- proxies

colibri_proxy_up() {
    [ -d "$COLIBRI_DIR" ] || die "colibri stack not found: $COLIBRI_DIR"
    [ -f "$COLIBRI_DIR/.env" ] || die "$COLIBRI_DIR/.env missing: run scripts/init-colibri-env.sh"
    say "  building/starting colibri Caddy..."
    compose "$COLIBRI_DIR" up -d --build
}

colibri_proxy_down() {
    [ -d "$COLIBRI_DIR" ] || return 0
    compose "$COLIBRI_DIR" down --remove-orphans >/dev/null 2>&1 || true
}

unsloth_proxy_down() {
    [ -d "$UNSLOTH_DIR" ] || return 0
    compose "$UNSLOTH_DIR" down --remove-orphans >/dev/null 2>&1 || true
}

# ---------------------------------------------------------------- stacks

stop_stack() {
    local name="$1" quiet="${2:-}"
    case "$name" in
        colibri)
            [ "$quiet" = quiet ] || say "-> stopping colibri"
            colibri_proxy_down
            colibri_app_down
            ;;
        unsloth)
            [ "$quiet" = quiet ] || say "-> stopping unsloth"
            unsloth_app_down
            unsloth_proxy_down
            ;;
        all)
            stop_stack colibri "$quiet"
            stop_stack unsloth "$quiet"
            ;;
        *) die "unknown stack: $name" ;;
    esac
}

start_stack() {
    local name="$1"
    case "$name" in
        colibri)
            say "==> exposing colibri"
            stop_stack unsloth quiet
            colibri_app_up
            wait_ports_free || die "ports 80/443 still busy after stopping unsloth"
            colibri_proxy_up
            ;;
        unsloth)
            say "==> exposing unsloth"
            stop_stack colibri quiet
            wait_ports_free || die "ports 80/443 still busy after stopping colibri"
            unsloth_app_up
            ;;
        *) die "unknown stack: $name" ;;
    esac
    wait_for_edge || true
    status
}

# ---------------------------------------------------------------- status / logs

status() {
    say ""
    say "edge-stack status"
    say "  containers:"
    docker ps -a --format '{{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null \
        | grep -E '^(colibri-caddy|caddy-proxy)[[:space:]]' \
        | sed 's/^/    /' || say "    (none)"
    say "  :80/:443 owners:"
    ss -ltnp 2>/dev/null | grep -E ':(80|443)[[:space:]]' | sed 's/^/    /' \
        || say "    (free)"
    say "  apps:"
    if container_running colibri-caddy && http_ok "$COLIBRI_GATEWAY/health"; then
        say "    colibri gateway  up    $COLIBRI_GATEWAY"
    else
        say "    colibri gateway  down"
    fi
    if container_running colibri-caddy && http_ok "$COLIBRI_UI/"; then
        say "    colibri UI       up    $COLIBRI_UI"
    else
        say "    colibri UI       down"
    fi
    if container_running caddy-proxy && http_ok "http://$UNSLOTH_HOST:$UNSLOTH_PORT/"; then
        say "    unsloth studio   up    http://$UNSLOTH_HOST:$UNSLOTH_PORT"
    else
        say "    unsloth studio   down"
    fi
    if ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE '(^| )0\.0\.0\.0:8000$|\[::\]:8000$'; then
        warn "colibri gateway is bound beyond loopback; run: (cd $COLI_ROOT && ./start-here.sh --host 127.0.0.1)"
    fi
}

logs_stack() {
    local name="$1"
    case "$name" in
        colibri)
            docker logs -f --tail=100 colibri-caddy
            ;;
        unsloth)
            docker logs -f --tail=100 caddy-proxy
            ;;
        *) die "unknown stack: $name" ;;
    esac
}

# ---------------------------------------------------------------- prompts

choose_stack() {
    [ -t 0 ] || die "no stack given and stdin is not a TTY; use: $0 up <colibri|unsloth> --yes"
    printf 'Which stack?\n  1) colibri  (MFA UI + Bearer API)\n  2) unsloth\n  q) quit\n> '
    local answer
    read -r answer
    case "$answer" in
        1|colibri|c) echo colibri ;;
        2|unsloth|u) echo unsloth ;;
        q|quit|Q) exit 0 ;;
        *) die "invalid choice: $answer" ;;
    esac
}

# ---------------------------------------------------------------- main

cmd=""
stack=""

while [ $# -gt 0 ]; do
    case "$1" in
        up|start|switch) cmd=up ;;
        down|stop)       cmd=down ;;
        status)          cmd=status ;;
        logs)            cmd=logs ;;
        -y|--yes|--no-input|--non-interactive) ASSUME_YES=1 ;;
        --no-app)        NO_APP=1 ;;
        -h|--help)       usage; exit 0 ;;
        colibri|unsloth|all) stack="$1" ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
    shift
done

[ -n "$stack" ] || stack="${EDGE_STACK:-}"

case "$cmd" in
    up)
        [ -n "$stack" ] || {
            [ "$ASSUME_YES" = 1 ] && die "up needs a stack with --yes: colibri or unsloth"
            stack="$(choose_stack)"
        }
        start_stack "$stack"
        ;;
    down)
        [ -n "$stack" ] || stack=all
        stop_stack "$stack"
        status
        ;;
    status)
        status
        ;;
    logs)
        [ -n "$stack" ] || {
            [ "$ASSUME_YES" = 1 ] && die "logs needs a stack with --yes: colibri or unsloth"
            stack="$(choose_stack)"
        }
        logs_stack "$stack"
        ;;
    "")
        if [ -t 0 ]; then
            stack="$(choose_stack)"
            start_stack "$stack"
        else
            usage
            exit 2
        fi
        ;;
esac
