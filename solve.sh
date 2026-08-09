#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DATE="$(date +%m%d)"

# --- Defaults ---
AGENTS="all"
TIMEOUT=7200
DANUS_TIMEOUT=7200  # Danus-specific cap: 2h regardless of --timeout
DRY_RUN=false
MAX_CONCURRENT=0  # 0 = unlimited
MAX_RETRIES=3     # auto-retry on API errors
STALL_MINUTES=10  # kill if log unchanged for this long
EARLY_STOP=0      # 0 = disabled; N = stop remaining agents after N succeed per problem
SKIP_CACHED=true  # skip if proof already exists from a prior run
KEY_INDEX=0       # round-robin key index from dispatch

# --- Parse args ---
usage() {
    cat <<'EOF'
Usage: ./solve.sh <problems_dir_or_file> [OPTIONS]

Dispatch math problems to multiple reasoning agents in parallel.
Each problem × each agent = one tmux session, all running concurrently.

Arguments:
  <problems_dir>    A directory containing problem subdirectories (each with profile.md),
                    OR a single .tex/.md file.

Options:
  --agents <list>     Comma-separated agent list (default: all)
                      Available: qed, iteris, rethlas, danus, reasflow
  --timeout <secs>    Per-agent timeout in seconds (default: 7200)
  --danus-timeout <s> Danus-specific hard cap in seconds (default: 7200 = 2h)
  --max-concurrent N  Max simultaneous tmux sessions (default: unlimited)
  --max-retries N     Retry on API/stall errors (default: 3)
  --stall-minutes N   Kill agent if log unchanged for N minutes (default: 10)
  --early-stop K      Stop remaining agents once K succeed per problem (default: 0=off)
  --no-cache          Re-run even if proof already exists from prior run
  --dry-run           Show what would run without executing
  -h, --help          Show this help

Examples:
  # All 25 problems × all 5 agents
  ./solve.sh problems/L1_distributed_opt

  # Specific agents only
  ./solve.sh problems/L1_distributed_opt --agents qed,danus,rethlas

  # Single problem, all agents
  ./solve.sh problems/L1_distributed_opt/q001_minibatch_unbiasedness

  # Whole benchmark
  ./solve.sh problems/ --agents all --timeout 3600

  # Limit concurrency
  ./solve.sh problems/ --max-concurrent 20
EOF
}

PROBLEM_INPUT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agents) AGENTS="$2"; shift 2 ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --danus-timeout) DANUS_TIMEOUT="$2"; shift 2 ;;
        --max-concurrent) MAX_CONCURRENT="$2"; shift 2 ;;
        --max-retries) MAX_RETRIES="$2"; shift 2 ;;
        --stall-minutes) STALL_MINUTES="$2"; shift 2 ;;
        --early-stop) EARLY_STOP="$2"; shift 2 ;;
        --key-index) KEY_INDEX="$2"; shift 2 ;;
        --no-cache) SKIP_CACHED=false; shift ;;
        --dry-run) DRY_RUN=true; shift ;;
        -h|--help) usage; exit 0 ;;
        __internal_*) break ;;
        *) PROBLEM_INPUT="$1"; shift ;;
    esac
done

# =============================================================================
# Internal dispatch mode (called from tmux sessions)
# =============================================================================
if [ "${1:-}" = "__internal_launch" ]; then
    AGENT="$2"
    PROBLEM_DIR="$3"
    OUTDIR="$4"
    TIMEOUT_INT="${5:-7200}"
    _MAX_RETRIES="${6:-3}"
    _STALL_MIN="${7:-10}"
    _EARLY_STOP="${8:-0}"
    _KEY_INDEX="${9:-0}"

    # Early-stop: if enough proofs already exist, skip this agent
    if [ "$_EARLY_STOP" -gt 0 ] && [ -f "$OUTDIR/.early_stop" ]; then
        echo "[early-stop] Skipping $AGENT — enough proofs already collected." > "$OUTDIR/$AGENT/stdout.log" 2>/dev/null || true
        exit 0
    fi

    # Load env
    source "$ROOT/config/keys.env" 2>/dev/null || true
    # Apply round-robin key
    export OPENAI_API_KEY="$(pick_key "$_KEY_INDEX")"
    export ANTHROPIC_API_KEY="$(pick_key "$_KEY_INDEX")"
    eval "$(conda shell.bash hook)"
    conda activate math-agents 2>/dev/null || true

    PROB_NAME="$(basename "$PROBLEM_DIR")"
    PROB_NAME="${PROB_NAME%.md}"
    PROB_NAME="${PROB_NAME%.tex}"

    # =========================================================================
    # Stall detection: background watchdog that kills the main process if the
    # log file stops growing for STALL_MIN minutes.
    # =========================================================================
    _start_watchdog() {
        local logfile="$1" main_pid="$2" stall_min="$3"
        (
            local last_size=0
            local stall_count=0
            local check_interval=60  # check every 60s
            local max_stalls=$(( stall_min ))  # stall_min checks of 60s each
            while kill -0 "$main_pid" 2>/dev/null; do
                sleep "$check_interval"
                local cur_size=0
                [ -f "$logfile" ] && cur_size=$(stat -c%s "$logfile" 2>/dev/null || echo 0)
                if [ "$cur_size" -eq "$last_size" ]; then
                    stall_count=$((stall_count + 1))
                    if [ "$stall_count" -ge "$max_stalls" ]; then
                        echo "[watchdog] Log stalled for ${stall_min}m, killing agent (pid=$main_pid)" >> "$logfile"
                        kill -TERM "$main_pid" 2>/dev/null
                        sleep 5
                        kill -9 "$main_pid" 2>/dev/null
                        exit 0
                    fi
                else
                    stall_count=0
                    last_size="$cur_size"
                fi
            done
        ) &
        echo $!
    }

    # =========================================================================
    # Retry logic: detect retryable errors in log, return 0 if should retry
    # =========================================================================
    _is_retryable() {
        local logfile="$1" exitcode="$2"
        # Stall-killed (exit 143=SIGTERM from watchdog)
        [ "$exitcode" = "143" ] && return 0
        # API capacity / rate limit errors
        if grep -qiE "at capacity|rate.limit|429|503|too many requests" "$logfile" 2>/dev/null; then
            return 0
        fi
        # Connection errors
        if grep -qiE "ECONNREFUSED|ECONNRESET|ETIMEDOUT|socket hang up" "$logfile" 2>/dev/null; then
            return 0
        fi
        return 1
    }

    # =========================================================================
    # Run agent with retry + stall detection
    # =========================================================================
    _get_logfile() {
        case "$AGENT" in
            qed)      echo "$OUTDIR/qed/stdout.log" ;;
            iteris)   echo "$OUTDIR/iteris/stdout.log" ;;
            rethlas)  echo "$OUTDIR/rethlas/stdout.log" ;;
            danus)    echo "$OUTDIR/danus/stdout.log" ;;
            reasflow) echo "$OUTDIR/reasflow/stdout.log" ;;
        esac
    }

    _run_once() {
        case "$AGENT" in
        qed)
            mkdir -p "$OUTDIR/qed"
            if [ -f "$PROBLEM_DIR/profile.md" ]; then
                cp "$PROBLEM_DIR/profile.md" "$ROOT/repos/QED/problem/problem.tex"
            elif [ -f "$PROBLEM_DIR" ]; then
                cp "$PROBLEM_DIR" "$ROOT/repos/QED/problem/problem.tex"
            fi
            cd "$ROOT/repos/QED"
            set +e
            timeout "$TIMEOUT_INT" bash run.sh \
                "$ROOT/repos/QED/problem/problem.tex" \
                "$OUTDIR/qed" \
                "$ROOT/repos/QED/config.yaml" \
                > "$OUTDIR/qed/stdout.log" 2>&1
            code=$?
            set -e
            echo "$code" > "$OUTDIR/qed/.exitcode"
            ;;
        iteris)
            mkdir -p "$OUTDIR/iteris"
            WORK="$OUTDIR/iteris/workspace"
            mkdir -p "$WORK"
            PROB_FILE=""
            if [ -f "$PROBLEM_DIR/profile.md" ]; then
                PROB_FILE="$(realpath "$PROBLEM_DIR/profile.md")"
            elif [ -f "$PROBLEM_DIR" ]; then
                PROB_FILE="$(realpath "$PROBLEM_DIR")"
            fi
            cd "$WORK"
            iteris new --source "$PROB_FILE" --allow-non-empty . > "$OUTDIR/iteris/stdout.log" 2>&1 || true
            set +e
            script -qfc "timeout $TIMEOUT_INT iteris run --foreground ." "$OUTDIR/iteris/stdout.log"
            code=$?
            set -e
            echo "$code" > "$OUTDIR/iteris/.exitcode"
            ;;
        rethlas)
            mkdir -p "$OUTDIR/rethlas"
            GEN="$ROOT/repos/rethlas/agents/generation"
            mkdir -p "$GEN/data/$PROB_NAME"
            if [ -f "$PROBLEM_DIR/profile.md" ]; then
                cp "$PROBLEM_DIR/profile.md" "$GEN/data/$PROB_NAME/$PROB_NAME.md"
            elif [ -f "$PROBLEM_DIR" ]; then
                cp "$PROBLEM_DIR" "$GEN/data/$PROB_NAME/$PROB_NAME.md"
            fi
            cd "$GEN"
            set +e
            PROBLEM_FILE="data/$PROB_NAME/$PROB_NAME.md" \
                timeout "$TIMEOUT_INT" bash tests/run_example.sh \
                > "$OUTDIR/rethlas/stdout.log" 2>&1
            code=$?
            set -e
            echo "$code" > "$OUTDIR/rethlas/.exitcode"
            cp -r "$GEN/results/$PROB_NAME" "$OUTDIR/rethlas/output" 2>/dev/null || true
            ;;
        danus)
            mkdir -p "$OUTDIR/danus"
            cd "$ROOT/repos/Danus"
            PROB_FILE=""
            if [ -f "$PROBLEM_DIR/profile.md" ]; then
                PROB_FILE="$PROBLEM_DIR/profile.md"
            elif [ -f "$PROBLEM_DIR" ]; then
                PROB_FILE="$PROBLEM_DIR"
            fi
            # Danus has a hard 2h cap: use the smaller of TIMEOUT_INT and DANUS_TIMEOUT env
            DANUS_CAP="${DANUS_TIMEOUT:-7200}"
            if [ "$TIMEOUT_INT" -lt "$DANUS_CAP" ]; then
                DANUS_CAP="$TIMEOUT_INT"
            fi
            set +e
            timeout "$DANUS_CAP" bash -c '
                source scripts/env.sh 2>/dev/null || true
                PROJECT="'"$PROB_NAME"'"
                PROBFILE="'"$PROB_FILE"'"
                OUTDIR_D="'"$OUTDIR"'"
                DANUS_CAP="'"$DANUS_CAP"'"

                # Create project (skip if exists)
                if [ ! -d "runtime/projects/$PROJECT" ]; then
                    python -m danus.orchestration new "$PROJECT" --roles high:3,xhigh:4 2>&1 || true
                fi
                PDIR="runtime/projects/$PROJECT"
                if [ -d "$PDIR" ] && [ -n "$PROBFILE" ]; then
                    cp "$PROBFILE" "$PDIR/PROBLEM.md"
                fi

                # Write .run_deadline so workers self-stop even if this script dies
                DEADLINE_EPOCH=$(( $(date +%s) + DANUS_CAP ))
                echo "$DEADLINE_EPOCH" > "$PDIR/.run_deadline"
                echo "[danus] Set .run_deadline = $DEADLINE_EPOCH ($(date -d @$DEADLINE_EPOCH +%H:%M:%S) local, ${DANUS_CAP}s from now)"

                # Assign and start workers
                for w in $(ls "$PDIR/workers/" 2>/dev/null); do
                    python -m danus.orchestration assign "$PROJECT/$w" \
                        --task "Read PROBLEM.md. Prove each statement rigorously. Write verified facts." 2>&1 || true
                done
                python -m danus.orchestration start "$PROJECT" 2>&1

                # Wait loop: poll fact_graph until deadline or stall
                START_T=$(date +%s)
                LAST_COUNT=0
                STALL=0
                while true; do
                    sleep 120
                    ELAPSED=$(( $(date +%s) - START_T ))
                    if [ "$ELAPSED" -ge "$DANUS_CAP" ]; then
                        echo "[danus] Timeout reached (${DANUS_CAP}s), stopping workers."
                        break
                    fi
                    CUR_COUNT=$(find "$PDIR/fact_graph" -name "*.md" 2>/dev/null | wc -l)
                    echo "[danus] elapsed=${ELAPSED}s facts=$CUR_COUNT"
                    if [ "$CUR_COUNT" -gt "$LAST_COUNT" ]; then
                        LAST_COUNT=$CUR_COUNT
                        STALL=0
                    else
                        STALL=$((STALL + 1))
                    fi
                    # Stall: 15 checks * 120s = 30min no new facts -> stop
                    if [ "$STALL" -ge 15 ] && [ "$CUR_COUNT" -gt 0 ]; then
                        echo "[danus] Stalled for 30min with $CUR_COUNT facts, stopping."
                        break
                    fi
                done

                # Stop workers (graceful via .stop file)
                python -m danus.orchestration stop "$PROJECT" 2>&1 || true
            ' > "$OUTDIR/danus/stdout.log" 2>&1
            code=$?
            set -e
            echo "$code" > "$OUTDIR/danus/.exitcode"
            cp -r "runtime/projects/$PROB_NAME" "$OUTDIR/danus/output" 2>/dev/null || true
            ;;
        reasflow)
            mkdir -p "$OUTDIR/reasflow"
            WORK="$OUTDIR/reasflow"
            if [ -f "$PROBLEM_DIR/profile.md" ]; then
                cp "$PROBLEM_DIR/profile.md" "$WORK/problem.md"
            elif [ -f "$PROBLEM_DIR" ]; then
                cp "$PROBLEM_DIR" "$WORK/problem.md"
            fi
            cd "$WORK"
            set +e
            timeout "$TIMEOUT_INT" codex exec \
                --skip-git-repo-check \
                --full-auto \
                "Read the problem in problem.md and produce a rigorous mathematical proof. Write the proof to proof.md." \
                > "$WORK/stdout.log" 2>&1
            code=$?
            set -e
            echo "$code" > "$WORK/.exitcode"
            ;;
        *)
            echo "Unknown agent: $AGENT"
            exit 1
            ;;
    esac
    }

    # --- Retry loop with stall detection ---
    LOGFILE="$(_get_logfile)"
    ATTEMPT=0
    FINAL_CODE=1

    while [ "$ATTEMPT" -lt "$_MAX_RETRIES" ]; do
        ATTEMPT=$((ATTEMPT + 1))

        if [ "$ATTEMPT" -gt 1 ]; then
            # Exponential backoff: 30s, 60s, 120s...
            BACKOFF=$(( 30 * (2 ** (ATTEMPT - 2)) ))
            echo "[retry] Attempt $ATTEMPT/$_MAX_RETRIES after ${BACKOFF}s backoff..." >> "$LOGFILE"
            sleep "$BACKOFF"
            # Clear old log for fresh attempt (keep backup)
            [ -f "$LOGFILE" ] && cp "$LOGFILE" "${LOGFILE}.attempt$((ATTEMPT-1))"
        fi

        # Start watchdog in background
        mkdir -p "$(dirname "$LOGFILE")"
        touch "$LOGFILE"

        # Run the agent in background so watchdog can kill just the agent
        _run_once &
        AGENT_PID=$!
        WATCHDOG_PID="$(_start_watchdog "$LOGFILE" "$AGENT_PID" "$_STALL_MIN")"

        # Wait for agent to finish
        WAIT_CODE=0
        wait "$AGENT_PID" 2>/dev/null || WAIT_CODE=$?

        # Kill watchdog
        kill "$WATCHDOG_PID" 2>/dev/null; wait "$WATCHDOG_PID" 2>/dev/null || true

        # Read exit code (from .exitcode file, or from wait status if killed)
        agent_dir="$OUTDIR/$AGENT"
        [ "$AGENT" = "reasflow" ] && agent_dir="$OUTDIR/reasflow"
        FINAL_CODE="$WAIT_CODE"
        if [ -f "$agent_dir/.exitcode" ]; then
            FINAL_CODE=$(cat "$agent_dir/.exitcode")
        fi

        # Success?
        if [ "$FINAL_CODE" = "0" ]; then
            break
        fi

        # Check if retryable
        if ! _is_retryable "$LOGFILE" "$FINAL_CODE"; then
            echo "[retry] Non-retryable error (code=$FINAL_CODE), giving up." >> "$LOGFILE"
            break
        fi

        echo "[retry] Retryable error detected (code=$FINAL_CODE), will retry..." >> "$LOGFILE"
    done

    # Write final attempt count
    echo "$ATTEMPT" > "$OUTDIR/$AGENT/.attempts" 2>/dev/null || true

    # --- Extract proof to unified location ---
    _extract_proof() {
        local agent="$1" outdir="$2"
        local dest="$outdir/proof_${agent}.md"
        case "$agent" in
            qed)
                [ -f "$outdir/qed/proof.md" ] && cp "$outdir/qed/proof.md" "$dest"
                ;;
            reasflow)
                if [ -f "$outdir/reasflow/proof.md" ]; then
                    cp "$outdir/reasflow/proof.md" "$dest"
                else
                    # Extract proof from stdout: take everything after "Proof:" line to end
                    python3 -c "
import sys, re
text = open('$outdir/reasflow/stdout.log').read()
# Find the last substantial proof block (after 'Proof:' or starting with math)
parts = re.split(r'(?m)^Proof:', text)
if len(parts) > 1:
    proof = parts[-1].strip()
else:
    # Fallback: find last block with LaTeX math
    blocks = re.findall(r'(?s)((?:Let|We prove|Condition on|By assumption|Consider).*?(?:unbiased|\\\\square|\\\$\\\$|QED|□))', text)
    proof = blocks[-1].strip() if blocks else ''
if proof:
    open('$dest', 'w').write(proof + '\n')
" 2>/dev/null || true
                    [ -s "$dest" ] || rm -f "$dest"
                fi
                ;;
            iteris)
                local ans="$outdir/iteris/workspace/results/workspace/answer.md"
                [ -f "$ans" ] && cp "$ans" "$dest"
                # fallback: any .md in results
                if [ ! -f "$dest" ]; then
                    local found
                    found="$(find "$outdir/iteris/workspace/results" -name "*.md" 2>/dev/null | head -1)"
                    [ -n "$found" ] && cp "$found" "$dest"
                fi
                ;;
            rethlas)
                local bp=""
                bp="$(find "$outdir/rethlas/output" -name "blueprint_verified.md" 2>/dev/null | head -1)"
                [ -n "$bp" ] && cp "$bp" "$dest"
                if [ ! -f "$dest" ]; then
                    bp="$(find "$outdir/rethlas/output" -name "blueprint.md" 2>/dev/null | head -1)"
                    [ -n "$bp" ] && cp "$bp" "$dest"
                fi
                ;;
            danus)
                # Danus stores results in fact graph; look for final proof
                local fg="$outdir/danus/output/fact_graph"
                if [ -d "$fg" ]; then
                    local latest
                    latest="$(ls -t "$fg"/*.md 2>/dev/null | head -1)"
                    [ -n "$latest" ] && cp "$latest" "$dest"
                fi
                ;;
        esac
    }
    _extract_proof "$AGENT" "$OUTDIR"

    # --- Early-stop: signal other agents if enough proofs collected ---
    if [ "$_EARLY_STOP" -gt 0 ] && [ -f "$OUTDIR/proof_${AGENT}.md" ]; then
        proof_count=$(find "$OUTDIR" -maxdepth 1 -name "proof_*.md" 2>/dev/null | wc -l)
        if [ "$proof_count" -ge "$_EARLY_STOP" ]; then
            touch "$OUTDIR/.early_stop"
            # Kill remaining agent sessions for this problem
            PROB_NAME_SHORT="$(basename "$OUTDIR")"
            for sess in $(tmux ls 2>/dev/null | grep "^s-${PROB_NAME_SHORT}-" | cut -d: -f1); do
                tmux kill-session -t "$sess" 2>/dev/null || true
            done
        fi
    fi

    exit 0
fi

# =============================================================================
# Main entry
# =============================================================================
if [ -z "$PROBLEM_INPUT" ]; then
    echo "Error: No problem input specified."
    usage
    exit 1
fi

# --- Resolve agent list ---
ALL_AGENTS=(qed iteris rethlas danus reasflow)
if [ "$AGENTS" = "all" ]; then
    SELECTED_AGENTS=("${ALL_AGENTS[@]}")
else
    IFS=',' read -ra SELECTED_AGENTS <<< "$AGENTS"
fi

# --- Collect problem directories ---
PROBLEMS=()
if [ -d "$PROBLEM_INPUT" ]; then
    if [ -f "$PROBLEM_INPUT/profile.md" ]; then
        # Single problem dir with profile.md
        PROBLEMS+=("$(realpath "$PROBLEM_INPUT")")
    else
        # First try: find subdirs with profile.md
        while IFS= read -r d; do
            PROBLEMS+=("$d")
        done < <(find "$(realpath "$PROBLEM_INPUT")" -name "profile.md" -exec dirname {} \; | sort)
        # Fallback: if no profile.md found, collect markdown/tex files recursively
        if [ ${#PROBLEMS[@]} -eq 0 ]; then
            while IFS= read -r f; do
                PROBLEMS+=("$f")
            done < <(find "$(realpath "$PROBLEM_INPUT")" -type f \( -name "*.md" -o -name "*.tex" \) ! -name "README.md" ! -name "index*" | sort)
        fi
    fi
elif [ -f "$PROBLEM_INPUT" ]; then
    PROBLEMS+=("$(realpath "$PROBLEM_INPUT")")
fi

if [ ${#PROBLEMS[@]} -eq 0 ]; then
    echo "Error: No problems found in $PROBLEM_INPUT"
    echo "  (Looking for directories containing profile.md, or .tex/.md files)"
    exit 1
fi

# --- Determine result directory name ---
INPUT_BASE="$(basename "$(realpath "$PROBLEM_INPUT")")"
# Strip extension for single files
INPUT_BASE="${INPUT_BASE%.md}"
INPUT_BASE="${INPUT_BASE%.tex}"
# If input is a single problem dir with profile.md, use parent+child
if [ -d "$PROBLEM_INPUT" ] && [ -f "$PROBLEM_INPUT/profile.md" ]; then
    INPUT_BASE="$(basename "$(dirname "$(realpath "$PROBLEM_INPUT")")")_$(basename "$PROBLEM_INPUT")"
fi
RESULT_BASE="$ROOT/results/${INPUT_BASE}_${DATE}"

# If already exists, append a letter (a, b, c...)
if [ -d "$RESULT_BASE" ]; then
    for suffix in b c d e f g h; do
        if [ ! -d "${RESULT_BASE}${suffix}" ]; then
            RESULT_BASE="${RESULT_BASE}${suffix}"
            break
        fi
    done
fi
mkdir -p "$RESULT_BASE"

# Update 'latest' symlink
ln -sfn "$RESULT_BASE" "$ROOT/results/latest"

# --- Write metadata ---
cat > "$RESULT_BASE/_meta.json" <<EOF
{
  "started": "$(date -Iseconds)",
  "input": "$PROBLEM_INPUT",
  "problems": ${#PROBLEMS[@]},
  "agents": ["$(IFS='","'; echo "${SELECTED_AGENTS[*]}")"],
  "timeout": $TIMEOUT,
  "max_concurrent": $MAX_CONCURRENT
}
EOF

TOTAL_TASKS=$(( ${#PROBLEMS[@]} * ${#SELECTED_AGENTS[@]} ))

echo "╔══════════════════════════════════════════════╗"
echo "║  Math Agents — Parallel Solver               ║"
echo "╠══════════════════════════════════════════════╣"
echo "║  Problems:    ${#PROBLEMS[@]}"
echo "║  Agents:      ${SELECTED_AGENTS[*]}"
echo "║  Total tasks: $TOTAL_TASKS (${#PROBLEMS[@]} × ${#SELECTED_AGENTS[@]})"
echo "║  Timeout:     ${TIMEOUT}s per task"
echo "║  Results:     $RESULT_BASE/"
echo "╚══════════════════════════════════════════════╝"
echo ""

if [ "$DRY_RUN" = true ]; then
    echo "--- DRY RUN ---"
    for prob in "${PROBLEMS[@]}"; do
        pname="$(basename "$prob")"
        for agent in "${SELECTED_AGENTS[@]}"; do
            echo "  [would launch] $pname × $agent"
        done
    done
    echo ""
    echo "Total: $TOTAL_TASKS sessions would be created."
    echo "Output: $RESULT_BASE/"
    exit 0
fi

# --- Cache check helper: find proof from any prior run ---
_has_cached_proof() {
    local prob_name="$1" agent="$2"
    # Search all prior result dirs for this problem+agent proof
    for dir in "$ROOT"/results/*/; do
        [ -d "$dir" ] || continue
        [ "$dir" = "$RESULT_BASE/" ] && continue
        if [ -f "$dir/$prob_name/proof_${agent}.md" ]; then
            echo "$dir/$prob_name/proof_${agent}.md"
            return 0
        fi
    done
    return 1
}

# --- Launch all tasks ---
LAUNCHED=0
SKIPPED=0
for prob in "${PROBLEMS[@]}"; do
    pname="$(basename "$prob")"
    pname="${pname%.md}"
    pname="${pname%.tex}"
    outdir="$RESULT_BASE/$pname"
    mkdir -p "$outdir"

    # Early-stop signal file for this problem
    STOP_FILE="$outdir/.early_stop"

    for agent in "${SELECTED_AGENTS[@]}"; do
        SESSION="s-${pname}-${agent}"
        SESSION="${SESSION:0:80}"

        # --- Result cache: skip if proof already exists ---
        if [ "$SKIP_CACHED" = true ]; then
            cached="$(_has_cached_proof "$pname" "$agent" || echo "")"
            if [ -n "$cached" ]; then
                # Copy cached proof into current result dir
                cp "$cached" "$outdir/proof_${agent}.md"
                echo "  [cached] $pname × $agent → $(basename "$(dirname "$(dirname "$cached")")")"
                SKIPPED=$((SKIPPED + 1))
                continue
            fi
        fi

        # Rate limiting
        if [ "$MAX_CONCURRENT" -gt 0 ]; then
            while [ "$(tmux ls 2>/dev/null | grep -c '^s-')" -ge "$MAX_CONCURRENT" ]; do
                sleep 5
            done
        fi

        # For danus, cap at DANUS_TIMEOUT
        AGENT_TIMEOUT="$TIMEOUT"
        if [ "$agent" = "danus" ] && [ "$DANUS_TIMEOUT" -lt "$TIMEOUT" ]; then
            AGENT_TIMEOUT="$DANUS_TIMEOUT"
        fi

        tmux new-session -d -s "$SESSION" \
            "DANUS_TIMEOUT='$DANUS_TIMEOUT' bash '$ROOT/solve.sh' __internal_launch '$agent' '$prob' '$outdir' '$AGENT_TIMEOUT' '$MAX_RETRIES' '$STALL_MINUTES' '$EARLY_STOP' '$((KEY_INDEX + LAUNCHED))'" 2>/dev/null || \
        tmux new-session -d -s "${SESSION}-${RANDOM}" \
            "DANUS_TIMEOUT='$DANUS_TIMEOUT' bash '$ROOT/solve.sh' __internal_launch '$agent' '$prob' '$outdir' '$AGENT_TIMEOUT' '$MAX_RETRIES' '$STALL_MINUTES' '$EARLY_STOP' '$((KEY_INDEX + LAUNCHED))'" 2>/dev/null || true

        LAUNCHED=$((LAUNCHED + 1))
    done
done

echo "Launched $LAUNCHED / $TOTAL_TASKS agent sessions."
[ "$SKIPPED" -gt 0 ] && echo "Skipped $SKIPPED (cached from prior runs)."
echo ""
echo "Monitor:"
echo "  ./status.sh                              # overview"
echo "  tmux ls | grep '^s-'                     # all sessions"
echo "  tmux attach -t s-<problem>-<agent>       # watch one"
echo "  tmux kill-server                         # kill everything"
echo ""
echo "Results: $RESULT_BASE/"
echo "  (also: results/latest/)"
