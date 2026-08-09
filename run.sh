#!/bin/bash
set -euo pipefail

# =============================================================================
# run.sh — 在 tmux 中启动 dispatch.sh，SSH 断开后继续运行
#
# 用户的主入口。自动评估难度、分级调度、后台运行。
#
# Usage:
#   ./run.sh problems/open_problems/     # 自动评估+调度+后台运行
#   ./run.sh problems/hard.md --level L3
#   ./run.sh --attach                    # 重新连接到运行中的 session
#   ./run.sh --stop                      # 停止所有调度
#   ./run.sh --status                    # 快速查看进度
#
# SSH 断开后重连查看：
#   tmux attach -t dispatch-master
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
SESSION="dispatch-master"

case "${1:-}" in
    --attach)
        tmux attach -t "$SESSION" 2>/dev/null || echo "No dispatch session running."
        exit 0
        ;;
    --stop)
        tmux kill-session -t "$SESSION" 2>/dev/null && echo "Dispatch stopped." || echo "No dispatch session."
        tmux ls 2>/dev/null | grep '^s-' | cut -d: -f1 | xargs -I{} tmux kill-session -t {} 2>/dev/null || true
        exit 0
        ;;
    --status)
        bash "$ROOT/status.sh" 2>/dev/null || true
        echo ""
        echo "Events (last 10):"
        tail -10 "$ROOT/results/latest/events.jsonl" 2>/dev/null || echo "  (no events yet)"
        exit 0
        ;;
    -h|--help)
        echo "Usage: ./run.sh <problems> [dispatch options]"
        echo ""
        echo "  ./run.sh problems/        Start dispatching (background tmux)"
        echo "  ./run.sh --attach         Attach to running dispatch"
        echo "  ./run.sh --stop           Stop everything"
        echo "  ./run.sh --status         Quick progress overview"
        echo ""
        echo "Dispatch options: --level auto|L1|L2|L3, --deadline <hours>, --no-escalate, --notify <cmd>"
        exit 0
        ;;
esac

if [ -z "${1:-}" ]; then
    echo "Error: No problem input. Usage: ./run.sh <problems_dir_or_file> [options]"
    exit 1
fi

# Kill existing session if any
tmux kill-session -t "$SESSION" 2>/dev/null || true

# Launch dispatch.sh in detached tmux
tmux new-session -d -s "$SESSION" -c "$ROOT" \
    "bash dispatch.sh $*; echo ''; echo 'Dispatch complete. Press enter to close.'; read"

echo "╔══════════════════════════════════════════════╗"
echo "║  Dispatch launched in background             ║"
echo "╠══════════════════════════════════════════════╣"
echo "║  Session:  $SESSION"
echo "║  Monitor:  tmux attach -t $SESSION"
echo "║  Status:   ./run.sh --status"
echo "║  Stop:     ./run.sh --stop"
echo "║  Results:  results/latest/"
echo "╚══════════════════════════════════════════════╝"
echo ""
echo "SSH 断开后系统继续运行。重连后用 tmux attach -t $SESSION 查看。"
