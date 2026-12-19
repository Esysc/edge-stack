#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PID_DIR="${SCRIPT_DIR}/.pids"
LOG_DIR="${SCRIPT_DIR}/logs"
STUDIO_PID_FILE="${PID_DIR}/unsloth-studio.pid"
STUDIO_LOG="${LOG_DIR}/unsloth-studio.log"

mkdir -p "$PID_DIR" "$LOG_DIR"

# Load .env if present
if [[ -f "${SCRIPT_DIR}/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "${SCRIPT_DIR}/.env"
    set +a
fi

STUDIO_HOST="${STUDIO_HOST:-192.168.x.x}"
STUDIO_PORT="${STUDIO_PORT:-8000}"
# Seconds cmd_start waits for the studio to accept connections. A cold start
# imports PyTorch/Unsloth/Transformers, so this can take a few minutes.
STUDIO_READY_TIMEOUT="${STUDIO_READY_TIMEOUT:-120}"

# Run the official installer on every start so upgrades are picked up. Set
# UNSLOTH_AUTO_UPDATE=0 in .env to manage the CLI yourself instead.
UNSLOTH_INSTALLER_URL="${UNSLOTH_INSTALLER_URL:-https://unsloth.ai/install.sh}"
UNSLOTH_AUTO_UPDATE="${UNSLOTH_AUTO_UPDATE:-1}"
UNSLOTH_TORCH_UPGRADE="${UNSLOTH_TORCH_UPGRADE:-1}"

# --- Helpers ---

ensure_unsloth_installed() {
    if [[ "$UNSLOTH_AUTO_UPDATE" != 1 ]]; then
        if command -v unsloth &>/dev/null; then
            return 0
        fi
        echo "    ERROR: Unsloth CLI not found and UNSLOTH_AUTO_UPDATE=$UNSLOTH_AUTO_UPDATE. Install it manually:"
        echo "           curl -fsSL $UNSLOTH_INSTALLER_URL -o /tmp/unsloth-install.sh"
        echo "           less /tmp/unsloth-install.sh   # review, then run: UNSLOTH_SKIP_AUTOSTART=1 sh /tmp/unsloth-install.sh"
        return 1
    fi

    local installer
    installer="$(mktemp "${TMPDIR:-/tmp}/unsloth-install.XXXXXX")"
    if ! curl -fsSL "$UNSLOTH_INSTALLER_URL" -o "$installer" || [[ ! -s "$installer" ]]; then
        echo "    ERROR: could not download the Unsloth installer from $UNSLOTH_INSTALLER_URL"
        rm -f "$installer"
        return 1
    fi

    if command -v unsloth &>/dev/null; then
        echo "    Unsloth CLI found. Running installer to check for upgrades..."
    else
        echo "    Unsloth CLI not found. Installing..."
    fi
    if ! UNSLOTH_SKIP_AUTOSTART=1 UNSLOTH_TORCH_UPGRADE="$UNSLOTH_TORCH_UPGRADE" sh "$installer"; then
        echo "    ERROR: Unsloth installer failed; the downloaded script is at $installer"
        return 1
    fi
    rm -f "$installer"

    if ! command -v unsloth &>/dev/null; then
        echo "    ERROR: Unsloth CLI still not found after the installer ran."
        return 1
    fi
    echo "    Unsloth installer finished; CLI is available."
}

is_studio_running() {
    if [[ -f "$STUDIO_PID_FILE" ]]; then
        local pid
        pid=$(cat "$STUDIO_PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

is_caddy_running() {
    docker ps --filter "name=caddy-proxy" --filter "status=running" -q 2>/dev/null | grep -q .
}

wait_for_port() {
    local host="$1" port="$2" timeout="${3:-10}" elapsed=0
    while ! (echo >/dev/tcp/"$host"/"$port") 2>/dev/null; do
        elapsed=$((elapsed + 1))
        if [[ $elapsed -ge $timeout ]]; then
            return 1
        fi
        sleep 1
    done
    return 0
}

# Blocks until the studio answers on STUDIO_HOST:STUDIO_PORT. Fails fast if the
# given PID dies while we wait, and reports how long the startup actually took.
wait_for_studio() {
    local pid="${1:-}" timeout="$STUDIO_READY_TIMEOUT" start_ts elapsed
    start_ts=$(date +%s)
    while ! wait_for_port "$STUDIO_HOST" "$STUDIO_PORT" 2; do
        elapsed=$(( $(date +%s) - start_ts ))
        if [[ -n "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
            echo "    ERROR: Unsloth Studio (PID $pid) exited after ${elapsed}s. Check $STUDIO_LOG"
            return 1
        fi
        if (( elapsed >= timeout )); then
            echo "    ERROR: Unsloth Studio did not listen on ${STUDIO_HOST}:${STUDIO_PORT} within ${timeout}s."
            if [[ -n "$pid" ]]; then
                echo "           PID $pid is still alive and may still be loading. Logs: $STUDIO_LOG"
            fi
            return 1
        fi
        echo "    Unsloth Studio not ready yet (${elapsed}s/${timeout}s), waiting..."
        sleep 2
    done
    echo "    Unsloth Studio is accepting connections (ready after $(( $(date +%s) - start_ts ))s)."
}

# --- Commands ---

cmd_start() {
    echo "==> Starting Caddy proxy..."
    if is_caddy_running; then
        echo "    Caddy is already running."
    else
        docker compose -f "${SCRIPT_DIR}/docker-compose.yml" up -d
        echo "    Caddy started."
    fi

    # Always check/upgrade the CLI on start, even when Studio is already
    # running and would otherwise take the early-return path below.
    ensure_unsloth_installed

    echo "==> Starting Unsloth Studio on ${STUDIO_HOST}:${STUDIO_PORT}..."
    if is_studio_running; then
        local running_pid
        running_pid=$(cat "$STUDIO_PID_FILE")
        if wait_for_port "$STUDIO_HOST" "$STUDIO_PORT" 1; then
            echo "    Unsloth Studio is already running (PID $running_pid)."
            return 0
        fi
        echo "    WARNING: PID $running_pid is alive but not accepting connections on ${STUDIO_HOST}:${STUDIO_PORT}."
        echo "             It may still be loading -- check '$0 logs', or '$0 restart' to relaunch it."
        return 1
    fi

    nohup unsloth studio -H "$STUDIO_HOST" -p "$STUDIO_PORT" \
        >>"$STUDIO_LOG" 2>&1 &
    local pid=$!
    echo "$pid" > "$STUDIO_PID_FILE"

    if ! wait_for_studio "$pid"; then
        # Drop the PID file only if the process is really gone; a slow start
        # still owns it and 'status'/'logs' should keep working.
        kill -0 "$pid" 2>/dev/null || rm -f "$STUDIO_PID_FILE"
        return 1
    fi

    echo "    Unsloth Studio started (PID $pid)."
    echo "    Logs: $STUDIO_LOG"
}

cmd_stop() {
    echo "==> Stopping Unsloth Studio..."
    if is_studio_running; then
        local pid
        pid=$(cat "$STUDIO_PID_FILE")
        kill "$pid" 2>/dev/null || true
        # Wait up to 10s for graceful shutdown
        for _ in $(seq 1 10); do
            if ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 1
        done
        # Force kill if still alive
        if kill -0 "$pid" 2>/dev/null; then
            echo "    Force killing PID $pid..."
            kill -9 "$pid" 2>/dev/null || true
        fi
        rm -f "$STUDIO_PID_FILE"
        echo "    Unsloth Studio stopped."
    else
        echo "    Unsloth Studio is not running."
        rm -f "$STUDIO_PID_FILE"
    fi

    echo "==> Stopping Caddy proxy..."
    if is_caddy_running; then
        docker compose -f "${SCRIPT_DIR}/docker-compose.yml" down
        echo "    Caddy stopped."
    else
        echo "    Caddy is not running."
    fi
}

cmd_restart() {
    cmd_stop
    sleep 1
    cmd_start
}

cmd_status() {
    echo "==> Unsloth Stack Status"
    echo ""

    if is_caddy_running; then
        echo "  Caddy:       running"
    else
        echo "  Caddy:       stopped"
    fi

    if is_studio_running; then
        local studio_pid
        studio_pid=$(cat "$STUDIO_PID_FILE")
        if wait_for_port "$STUDIO_HOST" "$STUDIO_PORT" 1; then
            echo "  Studio:      running (PID $studio_pid)"
        else
            echo "  Studio:      starting (PID $studio_pid) -- not accepting connections yet"
        fi
    else
        echo "  Studio:      stopped"
    fi

    echo ""
    echo "  Endpoint:    http://${STUDIO_HOST}:${STUDIO_PORT}"
    echo "  Logs:        ${STUDIO_LOG}"
}

cmd_logs() {
    if [[ -f "$STUDIO_LOG" ]]; then
        tail -f "$STUDIO_LOG"
    else
        echo "No logs found at $STUDIO_LOG"
        return 1
    fi
}

# --- Main ---

usage() {
    echo "Usage: $0 {start|stop|restart|status|logs}"
    echo ""
    echo "  start    Start Caddy proxy and Unsloth Studio"
    echo "  stop     Stop both services gracefully"
    echo "  restart  Stop then start"
    echo "  status   Show running state of both services"
    echo "  logs     Tail Unsloth Studio logs"
    exit 1
}

case "${1:-}" in
    start)   cmd_start ;;
    stop)    cmd_stop ;;
    restart) cmd_restart ;;
    status)  cmd_status ;;
    logs)    cmd_logs ;;
    *)       usage ;;
esac
