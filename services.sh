#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
LOGS="$ROOT/logs/services"
mkdir -p "$LOGS"

# Activate conda
eval "$(conda shell.bash hook)"
conda activate math-agents 2>/dev/null || true

# Load API keys
source "$ROOT/config/keys.env" 2>/dev/null || true

ALL_SERVICES=(rethlas-verify danus-verify)

usage() {
    cat <<EOF
Usage: ./services.sh <command>

Commands:
  start         Start all background services
  stop          Stop all background services
  status        Show status of all services
  logs <svc>    Tail logs for a service

Services:
  rethlas-verify    Rethlas verification HTTP service (port 8091)
  danus-verify      Danus cold-start verifier (port 8090)
EOF
}

start_rethlas_verify() {
    if tmux has-session -t rethlas-verify 2>/dev/null; then
        echo "[OK] rethlas-verify already running"
        return
    fi
    echo "[*] Starting Rethlas verification service on :8091..."
    tmux new-session -d -s rethlas-verify \
        "source $ROOT/config/keys.env; \
         eval \"\$(conda shell.bash hook)\"; conda activate math-agents; \
         cd $ROOT/repos/rethlas/agents/verification && \
         python -m uvicorn api.server:app --host 0.0.0.0 --port 8091 2>&1 | tee $LOGS/rethlas-verify.log"
    sleep 1
    if tmux has-session -t rethlas-verify 2>/dev/null; then
        echo "[OK] rethlas-verify started"
    else
        echo "[FAIL] rethlas-verify failed to start, check $LOGS/rethlas-verify.log"
    fi
}

start_danus_verify() {
    if tmux has-session -t danus-verify 2>/dev/null; then
        echo "[OK] danus-verify already running"
        return
    fi
    echo "[*] Starting Danus verification service on :8090..."
    tmux new-session -d -s danus-verify \
        "source $ROOT/config/keys.env; \
         eval \"\$(conda shell.bash hook)\"; conda activate math-agents; \
         cd $ROOT/repos/Danus && \
         bash scripts/start-verify.sh 2>&1 | tee $LOGS/danus-verify.log"
    sleep 1
    if tmux has-session -t danus-verify 2>/dev/null; then
        echo "[OK] danus-verify started"
    else
        echo "[FAIL] danus-verify failed to start, check $LOGS/danus-verify.log"
    fi
}

stop_all() {
    echo "[*] Stopping all services..."
    for sess in "${ALL_SERVICES[@]}"; do
        if tmux has-session -t "$sess" 2>/dev/null; then
            tmux kill-session -t "$sess"
            echo "  [OK] Stopped $sess"
        fi
    done
    echo "[OK] All services stopped"
}

show_status() {
    echo "Service Status:"
    echo "---"
    for sess in "${ALL_SERVICES[@]}"; do
        if tmux has-session -t "$sess" 2>/dev/null; then
            echo "  $sess: RUNNING"
        else
            echo "  $sess: STOPPED"
        fi
    done
}

case "${1:-}" in
    start)
        start_rethlas_verify
        start_danus_verify
        echo ""
        show_status
        ;;
    stop)
        stop_all
        ;;
    status)
        show_status
        ;;
    logs)
        svc="${2:-}"
        if [ -z "$svc" ]; then
            echo "Usage: ./services.sh logs <service-name>"
            exit 1
        fi
        if tmux has-session -t "$svc" 2>/dev/null; then
            tmux attach -t "$svc"
        else
            echo "Service '$svc' not running. Showing last log:"
            tail -50 "$LOGS/$svc.log" 2>/dev/null || echo "No log file found."
        fi
        ;;
    -h|--help|"")
        usage
        ;;
    *)
        echo "Unknown command: $1"
        usage
        exit 1
        ;;
esac