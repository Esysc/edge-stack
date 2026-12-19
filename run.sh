#!/usr/bin/env bash
# One entry point for the local AI stacks on this host (public edges are
# mutually exclusive; Strata is a loopback-only backend):
#
#   colibri  -> stacks/colibri (dedicated Caddy: MFA UI + Bearer API)
#   unsloth  -> stacks/unsloth (Caddy portal + Studio, started by its own run.sh)
#   strata   -> local OpenAI-compatible inference API (uses the colibri Caddy
#               edge for /strata/v1 and /strata/ui/, but starts no colibri app)
#
# colibri and unsloth both bind :80/:443 (network_mode: host), and unsloth Studio
# and the colibri gateway both want :8000, so only one public stack runs at a
# time. `up` stops the other one first. Strata is proxied through colibri at
# /strata/v1 and /strata/ui/ and never binds a public port. `up strata` also
# brings up that colibri Caddy proxy (unless --no-edge), stopping an unsloth
# proxy if needed.
#
# Usage:
#   ./run.sh                       interactive: choose the stack to expose
#   ./run.sh up [colibri|unsloth]  switch to that stack (stops the other)
#   ./run.sh up strata             start Strata + public Caddy edge (checks signed updates first)
#   ./run.sh down [colibri|unsloth|strata|all]
#   ./run.sh update strata         check/apply Strata updates in place
#   ./run.sh update strata --check  only report what would change
#   ./run.sh status
#   ./run.sh logs [colibri|unsloth|strata]
#
# Options:
#   -y, --yes, --no-input         never prompt; `up` then needs a stack name
#   --no-app                      manage only the Caddy proxy, not the app
#                                 (colibri gateway / unsloth Studio)
#   --edge, --no-edge             with `up strata`, start/skip the colibri Caddy
#                                 proxy for /strata/v1 and /strata/ui/
#   --update, --no-update         force/skip the Strata update check on start
#   --check                       with `update strata`, only check the feed
#   -h, --help
#
# Environment overrides (or edge.conf next to this script):
#   COLIBRI_DIR, UNSLOTH_DIR, COLI_LAUNCHER, COLIBRI_KEY_FILE,
#   COLIBRI_GATEWAY, COLIBRI_UI, UNSLOTH_HOST, UNSLOTH_PORT,
#   STRATA_BIN, STRATA_ENV_FILE, STRATA_AUTO_UPDATE, STRATA_UPDATE_WAIT,
#   STRATA_AUTO_EDGE, STRATA_TUNE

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

STRATA_DIR="${STRATA_DIR:-$ROOT/stacks/strata}"
STRATA_BIN="${STRATA_BIN:-$HOME/.local/bin/strata}"
STRATA_ENV_FILE="${STRATA_ENV_FILE:-$STRATA_DIR/.env}"
STRATA_HOST_ADDR="${STRATA_HOST_ADDR:-127.0.0.1}"
STRATA_PORT="${STRATA_PORT:-10001}"
STRATA_PRESET="${STRATA_PRESET:-IQ1_M 128K}"
# Keep process/edge.conf values for these knobs before the .env file is
# sourced: stacks/strata/.env is a default, not a higher-precedence override.
STRATA_AUTO_UPDATE_EXTERNAL="${STRATA_AUTO_UPDATE:-}"
STRATA_UPDATE_WAIT_EXTERNAL="${STRATA_UPDATE_WAIT:-}"
STRATA_UPDATE_FEED_EXTERNAL="${STRATA_UPDATE_FEED:-}"
STRATA_TUNE_EXTERNAL="${STRATA_TUNE:-}"
STRATA_AUTO_EDGE_EXTERNAL="${STRATA_AUTO_EDGE:-}"
STRATA_AUTO_UPDATE="${STRATA_AUTO_UPDATE:-1}"
STRATA_UPDATE_WAIT="${STRATA_UPDATE_WAIT:-300}"
# Optional tuning override. When unset, Strata uses the chosen preset's own
# tune setting (IQ1_M 128K requests thorough); set quick/skip to override it.
STRATA_TUNE="${STRATA_TUNE:-}"
# Strata has no Caddy of its own: the public /strata/v1 API and /strata/ui/
# page are served by the colibri Caddy container. Bring that proxy up with
# Strata unless told not to.
STRATA_AUTO_EDGE="${STRATA_AUTO_EDGE:-1}"

NO_APP=0
ASSUME_YES=0
CHECK_ONLY=0
AUTO_UPDATE_CLI=""
EDGE_CLI=""

say()  { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,35p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

strata_load_env() {
    if [ -f "$STRATA_ENV_FILE" ]; then
        # shellcheck disable=SC1090
        . "$STRATA_ENV_FILE"
    fi
    STRATA_HOST_ADDR="${STRATA_HOST_ADDR:-127.0.0.1}"
    STRATA_PORT="${STRATA_PORT:-10001}"
    STRATA_PRESET="${STRATA_PRESET:-IQ1_M 128K}"
    # Restore values supplied by the environment/edge.conf after the source.
    [ -n "$STRATA_AUTO_UPDATE_EXTERNAL" ] && STRATA_AUTO_UPDATE="$STRATA_AUTO_UPDATE_EXTERNAL"
    [ -n "$STRATA_UPDATE_WAIT_EXTERNAL" ] && STRATA_UPDATE_WAIT="$STRATA_UPDATE_WAIT_EXTERNAL"
    [ -n "$STRATA_UPDATE_FEED_EXTERNAL" ] && STRATA_UPDATE_FEED="$STRATA_UPDATE_FEED_EXTERNAL"
    [ -n "$STRATA_TUNE_EXTERNAL" ] && STRATA_TUNE="$STRATA_TUNE_EXTERNAL"
    [ -n "$STRATA_AUTO_EDGE_EXTERNAL" ] && STRATA_AUTO_EDGE="$STRATA_AUTO_EDGE_EXTERNAL"
    STRATA_AUTO_UPDATE="${STRATA_AUTO_UPDATE:-1}"
    STRATA_UPDATE_WAIT="${STRATA_UPDATE_WAIT:-300}"
    STRATA_TUNE="${STRATA_TUNE:-}"
    STRATA_AUTO_EDGE="${STRATA_AUTO_EDGE:-1}"
    # The explicit CLI flag has the highest precedence of all.
    [ -n "${AUTO_UPDATE_CLI:-}" ] && STRATA_AUTO_UPDATE="$AUTO_UPDATE_CLI"
    [ -n "${EDGE_CLI:-}" ] && STRATA_AUTO_EDGE="$EDGE_CLI"
    STRATA_UPSTREAM="${STRATA_UPSTREAM:-http://${STRATA_HOST_ADDR}:${STRATA_PORT}}"
}

colibri_public_host() {
    if [ -n "${COLIBRI_HOST:-}" ]; then
        printf '%s
' "$COLIBRI_HOST"
        return 0
    fi
    if [ -f "$COLIBRI_DIR/.env" ]; then
        local host
        host="$(grep -E '^COLIBRI_HOST=' "$COLIBRI_DIR/.env" | tail -n1 | cut -d= -f2-)"
        [ -n "$host" ] && printf '%s
' "$host"
    fi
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
    [ -x "$COLI_LAUNCHER" ] || return 0
    if ! http_ok "$COLIBRI_GATEWAY/health"; then
        # Still attempt stop in case the process is up but unhealthy/still starting.
        "$COLI_LAUNCHER" stop >/dev/null 2>&1 || true
        return 0
    fi
    say "  stopping colibri gateway..."
    "$COLI_LAUNCHER" stop || warn "colibri stop returned non-zero"
}

unsloth_app_up() {
    if [ "$NO_APP" = 1 ]; then
        say "  --no-app: starting only the unsloth Caddy container"
        compose "$UNSLOTH_DIR" up -d
        return 0
    fi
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

# Strata's own updater verifies a signed feed and only switches to a new engine
# after a test start, so it is safe to call from a non-interactive launcher.
# --stop-model/--start-again let it briefly restart an already loaded model.
strata_update_cmd() {
    local mode="$1"
    local -a args=(update)
    [ "$mode" = check ] && args+=(--check)
    args+=(--yes)
    if [ "$mode" = apply ]; then
        args+=(--stop-model --start-again --wait "$STRATA_UPDATE_WAIT")
    fi
    [ -n "${STRATA_UPDATE_FEED:-}" ] && args+=(--feed "$STRATA_UPDATE_FEED")
    "$STRATA_BIN" "${args[@]}"
}

strata_update_check() {
    [ -x "$STRATA_BIN" ] || die "strata binary not found: $STRATA_BIN"
    say "  checking Strata updates (signed feed)..."
    strata_update_cmd check
}

strata_update_apply() {
    [ -x "$STRATA_BIN" ] || die "strata binary not found: $STRATA_BIN"
    say "  checking Strata updates (signed feed)..."
    strata_update_cmd apply
}

strata_apply_updates() {
    [ "$STRATA_AUTO_UPDATE" = 1 ] || return 0
    [ "$NO_APP" = 0 ] || return 0
    if ! strata_update_apply; then
        # A feed/network failure must not prevent starting the installed engine.
        warn "Strata update failed; starting the installed version"
    fi
}

strata_app_up() {
    [ "$NO_APP" = 1 ] && return 0
    [ -f "$STRATA_ENV_FILE" ] || die "strata env missing: $STRATA_ENV_FILE (copy stacks/strata/.env.example and set STRATA_API_KEY)"
    strata_load_env
    [ -n "${STRATA_API_KEY:-}" ] || die "STRATA_API_KEY is missing or empty in $STRATA_ENV_FILE (refusing to start without a pinned API key)"
    case "$STRATA_API_KEY" in
        change-me-to-a-long-random-value|replace-me|changeme|CHANGE_ME*)
            die "STRATA_API_KEY in $STRATA_ENV_FILE is still a placeholder; set a real secret value"
            ;;
    esac
    [ -x "$STRATA_BIN" ] || die "strata binary not found: $STRATA_BIN"
    strata_apply_updates
    if curl -fsS -o /dev/null --max-time 2 "http://${STRATA_HOST_ADDR}:${STRATA_PORT}/health" >/dev/null 2>&1; then
        say "  strata already up (http://${STRATA_HOST_ADDR}:${STRATA_PORT})"
        strata_edge_up
        return 0
    fi
    say "  starting strata (${STRATA_PRESET})..."
    local -a args=(launch --preset "$STRATA_PRESET" --port "$STRATA_PORT" --no-tui --api-key-env STRATA_API_KEY)
    if [ -n "$STRATA_TUNE" ]; then
        args+=(--tune "$STRATA_TUNE")
    fi
    case "$STRATA_HOST_ADDR" in
        127.0.0.1|::1|localhost)
            # `--access local` means loopback already; Strata rejects an
            # explicit --listen here because it only accepts a real NIC
            # address with `--access address`.
            args+=(--access local)
            ;;
        *)
            args+=(--access address --listen "$STRATA_HOST_ADDR")
            ;;
    esac
    STRATA_API_KEY="$STRATA_API_KEY" "$STRATA_BIN" "${args[@]}"
    strata_edge_up
}

strata_app_down() {
    [ "$NO_APP" = 1 ] && return 0
    strata_load_env
    [ -x "$STRATA_BIN" ] || return 0
    if ! curl -fsS -o /dev/null --max-time 2 "http://${STRATA_HOST_ADDR}:${STRATA_PORT}/health" >/dev/null 2>&1; then
        # Still attempt stop in case the process is up but unhealthy/still starting.
        "$STRATA_BIN" launch --stop >/dev/null 2>&1 || true
        return 0
    fi
    say "  stopping strata..."
    "$STRATA_BIN" launch --stop || warn "strata stop returned non-zero"
}

strata_health() {
    strata_load_env
    curl -fsS -o /dev/null --max-time 2 "http://${STRATA_HOST_ADDR}:${STRATA_PORT}/health" >/dev/null 2>&1
}

# ---------------------------------------------------------------- proxies

colibri_proxy_up() {
    [ -d "$COLIBRI_DIR" ] || die "colibri stack not found: $COLIBRI_DIR"
    [ -f "$COLIBRI_DIR/.env" ] || die "$COLIBRI_DIR/.env missing: run scripts/init-colibri-env.sh"
    say "  building/starting colibri Caddy..."
    compose "$COLIBRI_DIR" up -d --build
}

container_env_value() {
    local name="$1" key="$2"
    docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$name" 2>/dev/null \
        | sed -n "s/^${key}=//p" | head -n 1
}

strata_upstream() {
    local host="$STRATA_HOST_ADDR"
    case "$host" in
        *:*) host="[$host]" ;;
    esac
    printf '%s:%s' "$host" "$STRATA_PORT"
}

# Strata has no Caddy of its own: the public /strata/v1 lane is in the colibri
# Caddy container. Bring up only that proxy, never a colibri app. An unsloth
# proxy must move aside because both Caddys own :80/:443.
strata_edge_up() {
    [ "$STRATA_AUTO_EDGE" = 1 ] || return 0
    local upstream current wait_for_app
    upstream="$(strata_upstream)"
    if container_running colibri-caddy; then
        current="$(container_env_value colibri-caddy STRATA_UPSTREAM)"
        if [ "$current" = "$upstream" ]; then
            say "  colibri Caddy already up (/strata/v1 + /strata/ui/ -> ${upstream})"
            return 0
        fi
        wait_for_app="$(container_env_value colibri-caddy WAIT_FOR_APP)"
        say "  reconciling colibri Caddy upstream (${current:-unknown} -> ${upstream})..."
        # Compose recreates the container only because STRATA_UPSTREAM
        # changed; keep any WAIT_FOR_APP setting it already had.
        WAIT_FOR_APP="${wait_for_app:-1}" STRATA_UPSTREAM="$upstream" colibri_proxy_up
        return 0
    fi
    say "  starting colibri Caddy for /strata/v1 and /strata/ui/..."
    unsloth_proxy_down
    wait_ports_free || die "ports 80/443 still busy; cannot start the public edge"
    # The edge is useful with only Strata running: do not wait for the
    # colibri UI, and proxy to the Strata address actually in use.
    WAIT_FOR_APP=0 STRATA_UPSTREAM="$upstream" colibri_proxy_up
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
    say "  edge:"
    if container_running colibri-caddy; then
        say "    caddy (colibri)  up    :80/:443 -> /strata/v1 + /strata/ui/"
    elif container_running caddy-proxy; then
        say "    caddy (unsloth)  up    :80/:443"
    else
        say "    caddy            down  (start with: ./run.sh up strata)"
    fi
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
    strata_load_env
    if strata_health; then
        local strata_public=""
        local strata_host
        strata_host="$(colibri_public_host || true)"
        [ -n "$strata_host" ] && strata_public=" (https://${strata_host}/strata/v1, UI /strata/ui/)"
        say "    strata api       up    http://${STRATA_HOST_ADDR}:${STRATA_PORT}${strata_public}"
    else
        say "    strata api       down"
    fi
    local nonloop
    nonloop="$(ss -ltnH 2>/dev/null | awk '{print $4}' | grep -E ':8000$' | grep -vE '^(127\.0\.0\.1|\[::1\]):8000$' || true)"
    if [ -n "$nonloop" ]; then
        warn "colibri gateway is bound beyond loopback (${nonloop}); run: (cd $COLI_ROOT && ./start-here.sh --host 127.0.0.1)"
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
    printf 'Which stack?\n  1) colibri  (MFA UI + Bearer API)\n  2) unsloth\n  3) strata   (local inference API only)\n  q) quit\n> '
    local answer
    read -r answer
    case "$answer" in
        1|colibri|c) echo colibri ;;
        2|unsloth|u) echo unsloth ;;
        3|strata|s) echo strata ;;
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
        update)          cmd=update ;;
        status)          cmd=status ;;
        logs)            cmd=logs ;;
        -y|--yes|--no-input|--non-interactive) ASSUME_YES=1 ;;
        --no-app)        NO_APP=1 ;;
        --update)        AUTO_UPDATE_CLI=1 ;;
        --no-update)     AUTO_UPDATE_CLI=0 ;;
        --edge)          EDGE_CLI=1 ;;
        --no-edge)       EDGE_CLI=0 ;;
        --check)         CHECK_ONLY=1 ;;
        -h|--help)       usage; exit 0 ;;
        colibri|unsloth|all|strata) stack="$1" ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
    shift
done

[ -n "$stack" ] || stack="${EDGE_STACK:-}"

case "$cmd" in
    up)
        [ -n "$stack" ] || {
            [ "$ASSUME_YES" = 1 ] && die "up needs a stack with --yes: colibri, unsloth, or strata"
            stack="$(choose_stack)"
        }
        case "$stack" in
            strata) say "==> starting strata"; strata_app_up; status ;;
            *) start_stack "$stack" ;;
        esac
        ;;
    down)
        [ -n "$stack" ] || stack=all
        case "$stack" in
            strata) say "-> stopping strata"; strata_app_down ;;
            all) stop_stack all; strata_app_down ;;
            *) stop_stack "$stack" ;;
        esac
        status
        ;;
    update)
        [ -n "$stack" ] || die "update needs a stack: strata"
        case "$stack" in
            strata)
                say "==> updating strata"
                strata_load_env
                if [ "$CHECK_ONLY" = 1 ]; then strata_update_check; else strata_update_apply; fi
                ;;
            *) die "updates are only supported for strata; use: $0 up $stack" ;;
        esac
        ;;
    status)
        status
        ;;
    logs)
        [ -n "$stack" ] || {
            [ "$ASSUME_YES" = 1 ] && die "logs needs a stack with --yes: colibri, unsloth, or strata"
            stack="$(choose_stack)"
        }
        case "$stack" in
            strata) strata_load_env; tail -f "${STRATA_LOG:-$HOME/.local/state/strata/serve.log}" ;;
            *) logs_stack "$stack" ;;
        esac
        ;;
    "")
        if [ -t 0 ]; then
            stack="$(choose_stack)"
            case "$stack" in
                strata) say "==> starting strata"; strata_app_up; status ;;
                *) start_stack "$stack" ;;
            esac
        else
            usage
            exit 2
        fi
        ;;
esac
