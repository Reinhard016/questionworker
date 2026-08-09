#!/bin/bash
set -euo pipefail

# =============================================================================
# dispatch.sh — 全自主分级调度器（SSH 断开后继续工作）
#
# 一行命令启动，自动评估难度、分级调度、监控、升级、完成检测。
# 所有组件在 tmux/setsid 下运行，关闭 SSH 后不中断。
#
# Usage:
#   ./dispatch.sh <problems_dir_or_file> [OPTIONS]
#   ./dispatch.sh problems/open_problems/ --level auto
#   ./dispatch.sh problems/hard.md --level L3 --deadline 6
#
# Options:
#   --level auto|L1|L2|L3   强制级别或自动评估 (default: auto)
#   --deadline <hours>       L3/Danus deadline (default: 4)
#   --no-escalate            禁止自动升级 (已是默认)
#   --escalate               启用超时自动升级 (L1→L2→L3)
#   --notify <cmd>           完成时执行通知命令
#   --dry-run                只评估不执行
#   -h, --help               帮助
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
DATE="$(date +%Y%m%d_%H%M%S)"

# --- Defaults ---
LEVEL="auto"
DEADLINE_HOURS=4
ESCALATE=false
NOTIFY_CMD=""
DRY_RUN=false

# --- Parse args ---
PROBLEM_INPUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --level) LEVEL="$2"; shift 2 ;;
        --deadline) DEADLINE_HOURS="$2"; shift 2 ;;
        --no-escalate) ESCALATE=false; shift ;;
        --escalate) ESCALATE=true; shift ;;
        --notify) NOTIFY_CMD="$2"; shift 2 ;;
        --dry-run) DRY_RUN=true; shift ;;
        -h|--help)
            sed -n '3,/^# ===/p' "$0" | head -n -1 | sed 's/^# //'
            exit 0 ;;
        *) PROBLEM_INPUT="$1"; shift ;;
    esac
done

if [ -z "$PROBLEM_INPUT" ]; then
    echo "Error: No problem input. Usage: ./dispatch.sh <problems_dir_or_file>"
    exit 1
fi

# --- Load env ---
source "$ROOT/config/keys.env" 2>/dev/null || true
eval "$(conda shell.bash hook 2>/dev/null)" || true
conda activate math-agents 2>/dev/null || true

# --- Collect problems ---
PROBLEMS=()
if [ -d "$PROBLEM_INPUT" ]; then
    if [ -f "$PROBLEM_INPUT/profile.md" ] || [ -f "$PROBLEM_INPUT/prompt.md" ]; then
        PROBLEMS+=("$(realpath "$PROBLEM_INPUT")")
    else
        while IFS= read -r d; do
            PROBLEMS+=("$d")
        done < <(find "$(realpath "$PROBLEM_INPUT")" \( -name "profile.md" -o -name "prompt.md" \) -exec dirname {} \; | sort -u)
        if [ ${#PROBLEMS[@]} -eq 0 ]; then
            while IFS= read -r f; do
                PROBLEMS+=("$f")
            done < <(find -L "$(realpath "$PROBLEM_INPUT")" -type f \( -name "*.md" -o -name "*.tex" \) ! -name "README.md" | sort)
        fi
    fi
elif [ -f "$PROBLEM_INPUT" ]; then
    PROBLEMS+=("$(realpath "$PROBLEM_INPUT")")
fi

if [ ${#PROBLEMS[@]} -eq 0 ]; then
    echo "Error: No problems found in $PROBLEM_INPUT"
    exit 1
fi

# --- Result directory ---
INPUT_BASE="$(basename "$(realpath "$PROBLEM_INPUT")")"
INPUT_BASE="${INPUT_BASE%.md}"
INPUT_BASE="${INPUT_BASE%.tex}"
RESULT_BASE="$ROOT/results/${INPUT_BASE}_${DATE}"
mkdir -p "$RESULT_BASE"
ln -sfn "$RESULT_BASE" "$ROOT/results/latest"

# --- Event logger ---
EVENTS="$RESULT_BASE/events.jsonl"
_log_event() {
    local type="$1"; shift
    echo "{\"ts\": \"$(date -Iseconds)\", \"type\": \"$type\", $*}" >> "$EVENTS"
}

# --- Assess difficulty ---
_assess() {
    local prob="$1"
    if [ "$LEVEL" != "auto" ]; then
        echo "$LEVEL"
        return
    fi
    bash "$ROOT/assess.sh" "$prob" 2>/dev/null
}

# --- Dispatch L1 (reasflow + rethlas, fast) ---
_dispatch_l1() {
    local prob="$1" pname="$2" outdir="$3" key_idx="${4:-0}"
    _log_event "dispatch" "\"problem\": \"$pname\", \"level\": \"L1\", \"agents\": [\"reasflow\", \"rethlas\"], \"key_idx\": $key_idx"
    bash "$ROOT/solve.sh" "$prob" --agents reasflow,rethlas --timeout 3600 --early-stop 1 --max-retries 3 --stall-minutes 10 --key-index "$key_idx" 2>/dev/null &
    wait $! || true
}

# --- Dispatch L2 (qed + rethlas + iteris, parallel) ---
_dispatch_l2() {
    local prob="$1" pname="$2" outdir="$3" key_idx="${4:-0}"
    _log_event "dispatch" "\"problem\": \"$pname\", \"level\": \"L2\", \"agents\": [\"qed\", \"rethlas\", \"iteris\"], \"key_idx\": $key_idx"
    bash "$ROOT/solve.sh" "$prob" --agents qed,rethlas,iteris --timeout 7200 --early-stop 2 --max-retries 3 --stall-minutes 15 --key-index "$key_idx" 2>/dev/null &
    wait $! || true
}

# --- Dispatch L3 (Danus) ---
_dispatch_l3() {
    local prob="$1" pname="$2" outdir="$3" key_idx="${4:-0}"
    _log_event "dispatch" "\"problem\": \"$pname\", \"level\": \"L3\", \"agents\": [\"danus\"], \"key_idx\": $key_idx"

    local DANUS_ROOT="$ROOT/repos/Danus"
    local PROJECT="dispatch_${pname}"

    # Load Danus env
    export $(grep -v '^#' "$DANUS_ROOT/config/codex.env" 2>/dev/null | xargs) 2>/dev/null || true
    export $(grep -v '^#' "$DANUS_ROOT/config/danus.env" 2>/dev/null | xargs) 2>/dev/null || true

    # Apply round-robin key for this project
    source "$ROOT/config/keys.env" 2>/dev/null || true
    export OPENAI_API_KEY="$(pick_key "$key_idx")"
    export ANTHROPIC_API_KEY="$(pick_key "$key_idx")"
    export DANUS_CODEX_API_KEY="$(pick_key "$key_idx")"

    # Ensure verify service is up
    bash "$DANUS_ROOT/scripts/services.sh" up verify 2>/dev/null || true

    # Create project (skip if exists)
    cd "$DANUS_ROOT"
    if [ ! -d "runtime/projects/$PROJECT" ]; then
        conda run -n math-agents python -m danus.orchestration new "$PROJECT" --roles high:3,xhigh:4 2>/dev/null || true
        # Copy problem
        local PROB_FILE=""
        [ -f "$prob/profile.md" ] && PROB_FILE="$prob/profile.md"
        [ -f "$prob/prompt.md" ] && PROB_FILE="$prob/prompt.md"
        [ -f "$prob" ] && PROB_FILE="$prob"
        [ -n "$PROB_FILE" ] && cp "$PROB_FILE" "runtime/projects/$PROJECT/PROBLEM.md"
    fi

    # Assign workers
    for w in high high2 high3 xhigh xhigh2 xhigh3 xhigh4; do
        if [ -d "runtime/projects/$PROJECT/workers/$w" ]; then
            conda run -n math-agents python -m danus.orchestration assign "$PROJECT/$w" \
                --task "Read PROBLEM.md. Prove the statement rigorously. Write verified facts." 2>/dev/null || true
        fi
    done

    # Set deadline
    local DEADLINE_TS=$(( $(date +%s) + DEADLINE_HOURS * 3600 ))
    echo "$DEADLINE_TS" > "runtime/projects/$PROJECT/.run_deadline"

    # Start workers
    conda run -n math-agents python -m danus.orchestration start "$PROJECT" 2>/dev/null || true

    # Launch auto-finalize watcher in background
    setsid bash "$ROOT/auto-finalize.sh" "$PROJECT" "$outdir" "$DEADLINE_HOURS" \
        </dev/null >"$outdir/auto-finalize.log" 2>&1 &

    cd "$ROOT"
}

# --- Check if a problem completed at a given level ---
_check_completed() {
    local outdir="$1" level="$2"
    case "$level" in
        L1)
            local count_l1
            count_l1=$(find "$outdir" -maxdepth 1 -name "proof_*.md" -size +0c 2>/dev/null | wc -l)
            [ "$count_l1" -ge 1 ] && return 0
            ;;
        L2)
            local count
            count=$(find "$outdir" -maxdepth 1 -name "proof_*.md" -size +0c 2>/dev/null | wc -l)
            [ "$count" -ge 1 ] && return 0
            ;;
        L3)
            [ -f "$outdir/.danus_done" ] && return 0
            ;;
    esac
    return 1
}

# --- Wait for completion (with optional escalation) ---
_wait_for_result() {
    local prob="$1" pname="$2" outdir="$3" level="$4"

    local timeout_map_L1=3600
    local timeout_map_L2=7200
    local timeout_map_L3=$(( DEADLINE_HOURS * 3600 + 600 ))

    local timeout_var="timeout_map_${level}"
    local max_wait="${!timeout_var}"
    local waited=0

    while [ "$waited" -lt "$max_wait" ]; do
        sleep 30
        waited=$((waited + 30))

        if _check_completed "$outdir" "$level"; then
            _log_event "completed" "\"problem\": \"$pname\", \"level\": \"$level\", \"duration\": $waited"
            return 0
        fi
    done

    # Timeout
    _log_event "timeout" "\"problem\": \"$pname\", \"level\": \"$level\", \"waited\": $waited"

    if [ "$ESCALATE" = true ]; then
        local next_level=""
        case "$level" in
            L1) next_level="L2" ;;
            L2) next_level="L3" ;;
            L3) _log_event "exhausted" "\"problem\": \"$pname\""; return 1 ;;
        esac
        echo "  [$pname] $level timed out, escalating to $next_level..." >&2
        _log_event "escalated" "\"problem\": \"$pname\", \"from\": \"$level\", \"to\": \"$next_level\""
        case "$next_level" in
            L2) _dispatch_l2 "$prob" "$pname" "$outdir" ;;
            L3) _dispatch_l3 "$prob" "$pname" "$outdir" ;;
        esac
        _wait_for_result "$prob" "$pname" "$outdir" "$next_level"
    else
        _log_event "failed" "\"problem\": \"$pname\", \"level\": \"$level\", \"note\": \"timeout, no escalation\""
        return 1
    fi
}

# =============================================================================
# Main dispatch loop
# =============================================================================

echo "╔══════════════════════════════════════════════╗"
echo "║  Math Agents — Autonomous Dispatcher         ║"
echo "╠══════════════════════════════════════════════╣"
echo "║  Problems:  ${#PROBLEMS[@]}"
echo "║  Level:     $LEVEL (auto = AI assessment)"
echo "║  Escalate:  $ESCALATE"
echo "║  Deadline:  ${DEADLINE_HOURS}h (L3 only)"
echo "║  Results:   $RESULT_BASE/"
echo "╚══════════════════════════════════════════════╝"
echo ""

# --- Assess all problems ---
declare -A PROBLEM_LEVELS
echo "Assessing problem difficulty..."
for prob in "${PROBLEMS[@]}"; do
    pname="$(basename "$prob")"
    pname="${pname%.md}"
    pname="${pname%.tex}"
    plevel="$(_assess "$prob")"
    PROBLEM_LEVELS["$pname"]="$plevel"
    echo "  $pname → $plevel"
done
echo ""

if [ "$DRY_RUN" = true ]; then
    echo "--- DRY RUN ---"
    for prob in "${PROBLEMS[@]}"; do
        pname="$(basename "$prob")"; pname="${pname%.md}"; pname="${pname%.tex}"
        echo "  $pname: ${PROBLEM_LEVELS[$pname]}"
    done
    exit 0
fi

_log_event "run_started" "\"problems\": ${#PROBLEMS[@]}, \"level_mode\": \"$LEVEL\", \"escalate\": $ESCALATE"

# --- Dispatch all problems ---
PROB_IDX=0
for prob in "${PROBLEMS[@]}"; do
    pname="$(basename "$prob")"
    pname="${pname%.md}"
    pname="${pname%.tex}"
    plevel="${PROBLEM_LEVELS[$pname]}"
    outdir="$RESULT_BASE/$pname"
    mkdir -p "$outdir"

    echo "[$pname] Dispatching at level $plevel (key #$((PROB_IDX % 4)))..."

    case "$plevel" in
        L1) _dispatch_l1 "$prob" "$pname" "$outdir" "$PROB_IDX" ;;
        L2) _dispatch_l2 "$prob" "$pname" "$outdir" "$PROB_IDX" ;;
        L3) _dispatch_l3 "$prob" "$pname" "$outdir" "$PROB_IDX" ;;
    esac

    # Wait for result in background (per problem)
    _wait_for_result "$prob" "$pname" "$outdir" "$plevel" &
    PROB_IDX=$((PROB_IDX + 1))
done

# Wait for all background waiters
wait

# --- Summary ---
echo ""
echo "All problems processed. Results: $RESULT_BASE/"
_log_event "run_completed" "\"results\": \"$RESULT_BASE\""

# Notification
if [ -n "$NOTIFY_CMD" ]; then
    eval "$NOTIFY_CMD" 2>/dev/null || true
fi
