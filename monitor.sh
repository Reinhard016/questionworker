#!/bin/bash
set -euo pipefail

# =============================================================================
# monitor.sh — 定期检查运行中的 agent，发现异常及时报告
#
# 用法：
#   ./monitor.sh                    # 前台运行，每60s检查一次
#   ./monitor.sh --interval 30      # 每30s检查
#   ./monitor.sh --once             # 只检查一次后退出
#   ./monitor.sh --daemon           # 后台运行（tmux session: monitor）
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
INTERVAL=60
ONCE=false
DAEMON=false
ALERT_FILE="$ROOT/results/latest/_alerts.log"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --interval) INTERVAL="$2"; shift 2 ;;
        --once) ONCE=true; shift ;;
        --daemon) DAEMON=true; shift ;;
        *) shift ;;
    esac
done

# Daemon mode: launch self in tmux
if [ "$DAEMON" = true ]; then
    tmux kill-session -t monitor 2>/dev/null || true
    tmux new-session -d -s monitor "bash '$ROOT/monitor.sh' --interval $INTERVAL"
    echo "[OK] Monitor started in tmux session 'monitor' (interval: ${INTERVAL}s)"
    echo "     tmux attach -t monitor   # view"
    echo "     tmux kill-session -t monitor  # stop"
    exit 0
fi

# --- Check functions ---

check_services() {
    local issues=()
    # Check rethlas verify service
    if ! tmux has-session -t rethlas-verify 2>/dev/null; then
        issues+=("rethlas-verify service is DOWN")
    fi
    # Check danus verify service
    if ! tmux has-session -t danus-verify 2>/dev/null; then
        issues+=("danus-verify service is DOWN")
    fi
    printf '%s\n' "${issues[@]}" 2>/dev/null || true
}

check_agents() {
    local issues=()
    local result_dir
    result_dir="$(readlink -f "$ROOT/results/latest" 2>/dev/null || echo "")"
    [ -z "$result_dir" ] && return

    for prob_dir in "$result_dir"/*/; do
        [ -d "$prob_dir" ] || continue
        local prob="$(basename "$prob_dir")"
        [ "$prob" = "_meta.json" ] && continue

        for agent in qed iteris rethlas danus reasflow; do
            local exitfile="$prob_dir/$agent/.exitcode"
            local logfile="$prob_dir/$agent/stdout.log"

            if [ -f "$exitfile" ]; then
                local code
                code=$(cat "$exitfile")
                if [ "$code" != "0" ]; then
                    local reason="exit=$code"
                    # Decode common exit codes
                    case "$code" in
                        124) reason="TIMEOUT" ;;
                        137) reason="OOM KILLED" ;;
                        139) reason="SEGFAULT" ;;
                    esac
                    # Check if already reported
                    if ! grep -qF "$prob/$agent: $reason" "$ALERT_FILE" 2>/dev/null; then
                        issues+=("$prob/$agent: FAILED ($reason)")
                    fi
                fi
            elif [ -f "$logfile" ]; then
                # Check for error patterns in running agents
                if grep -qi "FATAL\|panic\|Traceback.*Error\|ECONNREFUSED\|rate.limit" "$logfile" 2>/dev/null; then
                    local err
                    err="$(grep -i "FATAL\|panic\|Error\|ECONNREFUSED\|rate.limit" "$logfile" 2>/dev/null | tail -1 | cut -c1-80)"
                    if ! grep -qF "$prob/$agent" "$ALERT_FILE" 2>/dev/null; then
                        issues+=("$prob/$agent: ERROR in log → $err")
                    fi
                fi
            fi
        done
    done
    printf '%s\n' "${issues[@]}" 2>/dev/null || true
}

check_resources() {
    local issues=()
    # Memory check (warn if <10% free)
    local mem_avail mem_total pct
    mem_avail=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
    mem_total=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
    pct=$(( mem_avail * 100 / mem_total ))
    if [ "$pct" -lt 10 ]; then
        issues+=("LOW MEMORY: ${pct}% available ($(( mem_avail / 1048576 ))GB free)")
    fi
    # Disk check (warn if <5% free)
    local disk_pct
    disk_pct=$(df / | tail -1 | awk '{print $5}' | tr -d '%')
    if [ "$disk_pct" -gt 95 ]; then
        issues+=("LOW DISK: ${disk_pct}% used")
    fi
    printf '%s\n' "${issues[@]}" 2>/dev/null || true
}

# --- Main loop ---

report() {
    local ts
    ts="$(date '+%H:%M:%S')"

    # Collect issues
    local all_issues=()
    while IFS= read -r line; do
        [ -n "$line" ] && all_issues+=("$line")
    done < <(check_services)
    while IFS= read -r line; do
        [ -n "$line" ] && all_issues+=("$line")
    done < <(check_agents)
    while IFS= read -r line; do
        [ -n "$line" ] && all_issues+=("$line")
    done < <(check_resources)

    # Count running sessions
    local running
    running=$(tmux ls 2>/dev/null | grep -c '^s-' || echo 0)

    if [ ${#all_issues[@]} -gt 0 ]; then
        echo ""
        echo "╔══════════════════════════════════════════════╗"
        echo "║  ⚠  ALERT [$ts]                             ║"
        echo "╠══════════════════════════════════════════════╣"
        for issue in "${all_issues[@]}"; do
            echo "║  $issue"
        done
        echo "╚══════════════════════════════════════════════╝"
        echo ""

        # Append to alert log
        mkdir -p "$(dirname "$ALERT_FILE")"
        for issue in "${all_issues[@]}"; do
            echo "[$ts] $issue" >> "$ALERT_FILE"
        done
    else
        printf "\r[%s] OK — %d sessions running" "$ts" "$running"
    fi
}

echo "Monitor started (interval: ${INTERVAL}s, Ctrl+C to stop)"
echo ""

while true; do
    report
    [ "$ONCE" = true ] && exit 0
    sleep "$INTERVAL"
done
