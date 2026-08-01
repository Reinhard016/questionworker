#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DATE="$(date +%m%d)"

# --- Defaults ---
AGENTS="all"
TIMEOUT=7200
DRY_RUN=false
MAX_CONCURRENT=0  # 0 = unlimited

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
  --max-concurrent N  Max simultaneous tmux sessions (default: unlimited)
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
        --max-concurrent) MAX_CONCURRENT="$2"; shift 2 ;;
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

    # Load env
    source "$ROOT/config/keys.env" 2>/dev/null || true
    eval "$(conda shell.bash hook)"
    conda activate math-agents 2>/dev/null || true

    PROB_NAME="$(basename "$PROBLEM_DIR")"
    PROB_NAME="${PROB_NAME%.md}"
    PROB_NAME="${PROB_NAME%.tex}"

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
            PROB_FILE="$PROBLEM_DIR/profile.md"
            [ -f "$PROB_FILE" ] || PROB_FILE="$PROBLEM_DIR"
            set +e
            timeout "$TIMEOUT_INT" bash -c '
                source scripts/env.sh 2>/dev/null || true
                PROJECT="'"$PROB_NAME"'"
                PROBFILE="'"$PROB_FILE"'"
                python -m danus.orchestration new "$PROJECT" --roles high:2,xhigh:2 2>&1 || true
                PDIR="runtime/projects/$PROJECT"
                if [ -d "$PDIR" ]; then
                    cp "$PROBFILE" "$PDIR/PROBLEM.md"
                fi
                for w in high high2 xhigh xhigh2; do
                    python -m danus.orchestration assign "$PROJECT/$w" --task "Prove the statement in PROBLEM.md. Write a rigorous proof." 2>&1 || true
                done
                python -m danus.orchestration start "$PROJECT" 2>&1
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

# --- Launch all tasks ---
LAUNCHED=0
for prob in "${PROBLEMS[@]}"; do
    pname="$(basename "$prob")"
    pname="${pname%.md}"
    pname="${pname%.tex}"
    outdir="$RESULT_BASE/$pname"
    mkdir -p "$outdir"

    for agent in "${SELECTED_AGENTS[@]}"; do
        SESSION="s-${pname}-${agent}"
        SESSION="${SESSION:0:80}"

        # Rate limiting
        if [ "$MAX_CONCURRENT" -gt 0 ]; then
            while [ "$(tmux ls 2>/dev/null | grep -c '^s-')" -ge "$MAX_CONCURRENT" ]; do
                sleep 5
            done
        fi

        tmux new-session -d -s "$SESSION" \
            "bash '$ROOT/solve.sh' __internal_launch '$agent' '$prob' '$outdir' '$TIMEOUT'" 2>/dev/null || \
        tmux new-session -d -s "${SESSION}-${RANDOM}" \
            "bash '$ROOT/solve.sh' __internal_launch '$agent' '$prob' '$outdir' '$TIMEOUT'" 2>/dev/null || true

        LAUNCHED=$((LAUNCHED + 1))
    done
done

echo "Launched $LAUNCHED / $TOTAL_TASKS agent sessions."
echo ""
echo "Monitor:"
echo "  ./status.sh                              # overview"
echo "  tmux ls | grep '^s-'                     # all sessions"
echo "  tmux attach -t s-<problem>-<agent>       # watch one"
echo "  tmux kill-server                         # kill everything"
echo ""
echo "Results: $RESULT_BASE/"
echo "  (also: results/latest/)"
