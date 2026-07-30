#!/bin/bash
set -euo pipefail

# =============================================================================
# run.sh — One-command entry point for the math-agents pipeline
#
# Usage:
#   ./run.sh /path/to/problems
#   ./run.sh /path/to/problem.md
#   ./run.sh /path/to/problems --timeout 7200
#
# This launches a Codex orchestrator that:
#   1. Analyzes the problems
#   2. Starts all agents in parallel
#   3. Monitors until completion
#   4. Judges results and writes verdict.md + summary.md
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# Activate conda env for codex
eval "$(conda shell.bash hook)"
conda activate math-agents 2>/dev/null || true

# Load API keys
source "$ROOT/config/keys.env" 2>/dev/null || true

PROBLEM_PATH="${1:?Usage: ./run.sh <problem_path> [--timeout N]}"
shift
EXTRA_ARGS="$*"

# Ensure services are running
bash services.sh start 2>/dev/null || true

echo "╔══════════════════════════════════════════════╗"
echo "║  Math Agents — Autonomous Pipeline           ║"
echo "╠══════════════════════════════════════════════╣"
echo "║  Input:  $PROBLEM_PATH"
echo "║  Mode:   Full auto (dispatch → monitor → judge)"
echo "╚══════════════════════════════════════════════╝"
echo ""

# Launch Codex as orchestrator
exec codex exec \
    --full-auto \
    --skip-git-repo-check \
    -m gpt-5.4 \
    "You are the math-agents orchestrator. Follow the skill in .codex/skills/solve-problems.md exactly.

Your task: process the problems at '$PROBLEM_PATH'.
Extra args: $EXTRA_ARGS

Steps:
1. Check services: run 'bash services.sh status' and start if needed.
2. Dispatch: run 'bash solve.sh \"$PROBLEM_PATH\" --timeout 3600 $EXTRA_ARGS'
3. Monitor: loop 'bash status.sh' every 60 seconds until all agents show done (✓ or ✗). While waiting, if no progress for 10+ minutes on a specific agent, check its stdout.log tail for errors.
4. Judge: once all done, for each problem read all proof_*.md files in results/latest/<problem>/. Write a verdict.md there comparing the proofs (which is best, quality assessment, agreements/disagreements).
5. Summarize: write results/latest/summary.md with a table of all problems and their best results.
6. Print the final summary to stdout.

Important:
- Work from ~/math-agents/ directory.
- The monitor loop should 'sleep 60' between checks.
- Read actual file contents for judging, not just filenames.
- Be honest about proof quality — if you can't assess specialized math, say so."
