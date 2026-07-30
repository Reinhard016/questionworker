#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TARGET="${1:-latest}"

# Resolve target
if [ "$TARGET" = "latest" ]; then
    RESULT_DIR="$(readlink -f "$ROOT/results/latest" 2>/dev/null || echo "")"
else
    # Allow partial match
    RESULT_DIR="$(ls -d "$ROOT/results/"*"$TARGET"* 2>/dev/null | tail -1)"
fi

if [ -z "$RESULT_DIR" ] || [ ! -d "$RESULT_DIR" ]; then
    echo "No results found."
    echo ""
    echo "Available runs:"
    ls -1 "$ROOT/results/" 2>/dev/null | grep -v "^latest$" | sort
    exit 0
fi

RUN_NAME="$(basename "$RESULT_DIR")"

# Count active sessions
ACTIVE=$(tmux ls 2>/dev/null | grep -c '^s-' || echo 0)

echo "╔══════════════════════════════════════════════╗"
echo "║  Math Agents — Status                        ║"
echo "╠══════════════════════════════════════════════╣"
echo "║  Run:      $RUN_NAME"
echo "║  Active:   $ACTIVE sessions"
if [ -f "$RESULT_DIR/_meta.json" ]; then
    STARTED="$(grep '"started"' "$RESULT_DIR/_meta.json" | cut -d'"' -f4)"
    echo "║  Started:  $STARTED"
fi
echo "╚══════════════════════════════════════════════╝"
echo ""

# Summarize per-problem results
DONE=0
RUNNING=0
FAILED=0
PROOFS=0

printf "%-45s %-8s %-8s %-8s %-8s %-8s  %s\n" "PROBLEM" "qed" "iteris" "rethlas" "danus" "reasflow" "proofs"
printf "%-45s %-8s %-8s %-8s %-8s %-8s  %s\n" "───────" "───" "──────" "───────" "─────" "────────" "──────"

for prob_dir in "$RESULT_DIR"/*/; do
    [ -d "$prob_dir" ] || continue
    prob="$(basename "$prob_dir")"
    [ "$prob" = "_meta.json" ] && continue

    row="$(printf "%-45s" "${prob:0:45}")"
    proof_count=0

    for agent in qed iteris rethlas danus reasflow; do
        if [ -f "$prob_dir/$agent/.exitcode" ]; then
            code=$(cat "$prob_dir/$agent/.exitcode")
            if [ "$code" = "0" ]; then
                row+="$(printf " %-8s" "✓")"
                DONE=$((DONE + 1))
            else
                row+="$(printf " %-8s" "✗($code)")"
                FAILED=$((FAILED + 1))
            fi
        elif [ -d "$prob_dir/$agent" ]; then
            row+="$(printf " %-8s" "⟳")"
            RUNNING=$((RUNNING + 1))
        else
            row+="$(printf " %-8s" "-")"
        fi
        # Check for extracted proof
        if [ -f "$prob_dir/proof_${agent}.md" ]; then
            proof_count=$((proof_count + 1))
        fi
    done
    PROOFS=$((PROOFS + proof_count))
    row+="$(printf "  %s" "${proof_count}/5")"
    echo "$row"
done

echo ""
echo "Summary: $DONE done, $RUNNING running, $FAILED failed | $PROOFS proofs extracted"
echo ""
echo "View proofs:"
echo "  cat results/$RUN_NAME/<problem>/proof_qed.md"
echo "  cat results/$RUN_NAME/<problem>/proof_reasflow.md"
echo "  ls  results/$RUN_NAME/<problem>/proof_*.md"
echo ""
echo "Other commands:"
echo "  tmux attach -t s-<problem>-<agent>   # watch one"
echo "  tmux kill-session -t <session>       # stop one"
echo "  tmux kill-server                     # stop all"
echo "  ./status.sh <run_name>               # view specific run"
echo ""
echo "All runs:"
ls -1 "$ROOT/results/" 2>/dev/null | grep -v "^latest$" | sort
