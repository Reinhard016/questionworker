#!/bin/bash
set -euo pipefail

# =============================================================================
# auto-finalize.sh — Danus 自动完成检测 + 论文生成
#
# 后台运行，监控 Danus fact graph。当以下任一条件满足时自动停止并生成论文：
#   1. .run_deadline 到达
#   2. fact graph 连续 30 分钟无新增
#
# Usage (internal, called by dispatch.sh):
#   ./auto-finalize.sh <project_name> <output_dir> <deadline_hours>
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
DANUS_ROOT="$ROOT/repos/Danus"

PROJECT="${1:?Usage: auto-finalize.sh <project> <outdir> <deadline_hours>}"
OUTDIR="${2:-.}"
DEADLINE_HOURS="${3:-4}"

# Load env
source "$ROOT/config/keys.env" 2>/dev/null || true
eval "$(conda shell.bash hook 2>/dev/null)" || true
conda activate math-agents 2>/dev/null || true
export $(grep -v '^#' "$DANUS_ROOT/config/codex.env" 2>/dev/null | xargs) 2>/dev/null || true
export $(grep -v '^#' "$DANUS_ROOT/config/danus.env" 2>/dev/null | xargs) 2>/dev/null || true

FACT_DIR="$DANUS_ROOT/runtime/projects/$PROJECT/fact_graph/facts"
STALL_THRESHOLD=1800  # 30 minutes with no new facts → converged

LAST_FACT_COUNT=0
STALL_SINCE=$(date +%s)
CHECK_INTERVAL=60

echo "[auto-finalize] Watching project '$PROJECT' (deadline: ${DEADLINE_HOURS}h, stall: ${STALL_THRESHOLD}s)"

while true; do
    sleep "$CHECK_INTERVAL"

    NOW=$(date +%s)

    # Count current facts
    FACT_COUNT=0
    if [ -d "$FACT_DIR" ]; then
        FACT_COUNT=$(ls "$FACT_DIR" | wc -l)
    fi

    # Check: did facts grow?
    if [ "$FACT_COUNT" -gt "$LAST_FACT_COUNT" ]; then
        echo "[auto-finalize] $(date +%H:%M) facts: $LAST_FACT_COUNT → $FACT_COUNT"
        LAST_FACT_COUNT=$FACT_COUNT
        STALL_SINCE=$NOW
    fi

    # Condition 1: deadline reached
    DEADLINE_FILE="$DANUS_ROOT/runtime/projects/$PROJECT/.run_deadline"
    if [ -f "$DEADLINE_FILE" ]; then
        DEADLINE_TS=$(cat "$DEADLINE_FILE")
        if [ "$NOW" -ge "$DEADLINE_TS" ]; then
            echo "[auto-finalize] Deadline reached. Stopping workers..."
            break
        fi
    fi

    # Condition 2: stall (no new facts for STALL_THRESHOLD seconds)
    STALL_DURATION=$((NOW - STALL_SINCE))
    if [ "$FACT_COUNT" -gt 0 ] && [ "$STALL_DURATION" -ge "$STALL_THRESHOLD" ]; then
        echo "[auto-finalize] Stall detected (${STALL_DURATION}s no new facts). Stopping workers..."
        break
    fi

    # Condition 3: all workers stopped on their own
    STATUS="$(cd "$DANUS_ROOT" && conda run -n math-agents python -m danus.orchestration status "$PROJECT" 2>/dev/null || echo "")"
    if [ -n "$STATUS" ] && ! echo "$STATUS" | grep -q "running"; then
        echo "[auto-finalize] All workers stopped. Proceeding to finalize..."
        break
    fi
done

# --- Stop workers ---
cd "$DANUS_ROOT"
conda run -n math-agents python -m danus.orchestration stop "$PROJECT" 2>/dev/null || true
sleep 10

FINAL_FACTS=$(ls "$FACT_DIR" 2>/dev/null | wc -l)
echo "[auto-finalize] Final fact count: $FINAL_FACTS"

# --- Generate paper via codex exec ---
if [ "$FINAL_FACTS" -gt 0 ]; then
    echo "[auto-finalize] Generating paper..."
    mkdir -p "$DANUS_ROOT/runtime/projects/$PROJECT/paper"

    timeout 1800 codex exec \
        --skip-git-repo-check \
        --full-auto \
        "Use the write-paper skill to produce a LaTeX paper for project '$PROJECT'. The fact graph has $FINAL_FACTS verified facts. Write a complete amsart paper. Compile to PDF. Project dir: runtime/projects/$PROJECT" \
        > "$DANUS_ROOT/runtime/projects/$PROJECT/paper/write_paper.log" 2>&1 || true

    # Copy results to output dir
    if [ -f "$DANUS_ROOT/runtime/projects/$PROJECT/paper/main.pdf" ]; then
        cp "$DANUS_ROOT/runtime/projects/$PROJECT/paper/main.pdf" "$OUTDIR/paper.pdf" 2>/dev/null || true
        cp "$DANUS_ROOT/runtime/projects/$PROJECT/paper/main.tex" "$OUTDIR/paper.tex" 2>/dev/null || true
        echo "[auto-finalize] Paper generated: $OUTDIR/paper.pdf"
    fi
fi

# Mark as done
touch "$OUTDIR/.danus_done"
echo "[auto-finalize] Done. Facts=$FINAL_FACTS, output=$OUTDIR/"
