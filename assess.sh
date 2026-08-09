#!/bin/bash
set -euo pipefail

# =============================================================================
# assess.sh — 问题难度评估（AI 主导），输出 L1/L2/L3
#
# 通过 AI 分析问题的实际数学内容来评估难度，而不是靠关键词匹配。
#
# Usage:
#   ./assess.sh <problem_file_or_dir>
#
# Output: L1, L2, or L3 (to stdout), reasoning to stderr
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
source "$ROOT/config/keys.env" 2>/dev/null || true

PROBLEM_INPUT="${1:?Usage: ./assess.sh <problem_file_or_dir>}"

# --- Read problem content ---
CONTENT=""
if [ -d "$PROBLEM_INPUT" ]; then
    if [ -f "$PROBLEM_INPUT/profile.md" ]; then
        CONTENT="$(cat "$PROBLEM_INPUT/profile.md")"
    elif [ -f "$PROBLEM_INPUT/prompt.md" ]; then
        CONTENT="$(cat "$PROBLEM_INPUT/prompt.md")"
    else
        CONTENT="$(find "$PROBLEM_INPUT" -name "*.md" -not -name "README.md" -exec cat {} \; 2>/dev/null | head -200)"
    fi
elif [ -f "$PROBLEM_INPUT" ]; then
    CONTENT="$(cat "$PROBLEM_INPUT")"
fi

if [ -z "$CONTENT" ]; then
    echo "  [fallback] empty content → L2" >&2
    echo "L2"
    exit 0
fi

# --- AI difficulty assessment ---
# Truncate to ~3000 chars to keep API cost low but give enough context
TRUNCATED="${CONTENT:0:3000}"
ESCAPED="$(echo "$TRUNCATED" | python3 -c 'import sys,json; print(json.dumps(sys.stdin.read()))')"

API_BASE="${OPENAI_BASE_URL:-https://llmmelon.cloud/v1}"

AI_RESULT="$(curl -s --max-time 60 \
    "${API_BASE}/chat/completions" \
    -H "Authorization: Bearer ${OPENAI_API_KEY:-}" \
    -H "Content-Type: application/json" \
    -d "$(python3 -c "
import json, sys
content = $ESCAPED
prompt = '''You are routing math problems to automated proof agents. Your job is NOT to judge absolute mathematical difficulty, but to predict WHICH TIER of agents is most likely to produce useful output for this problem.

The system has:
- L1 agents (reasflow + rethlas): Single-shot reasoners, ~1h budget. They produce a proof attempt in one pass. They succeed when: the problem has a clear proof strategy, key techniques are identifiable from the statement, or the problem reduces to applying/combining known results. They often produce useful partial results, counterexamples, or proof sketches even on hard problems — as long as the DIRECTION is clear.

- L2 agents (qed + rethlas + iteris): Three parallel agents, ~2h budget. They explore multiple approaches simultaneously. They succeed when: the problem needs creative combination of techniques, there are several plausible attack angles, or the problem benefits from a research-workspace style exploration. Good for problems where the tools exist but need assembly.

- L3 agent (Danus): 7-worker parallel system with fact verification, ~4h budget. Expensive. Reserve for problems where: no single proof attempt can succeed because the problem requires building up intermediate results systematically, OR the problem genuinely needs multi-angle exploration with verified intermediate facts, OR previous lighter agents would certainly produce nothing useful.

ROUTING CRITERIA — think about what the agents can DO, not how hard the math is:

Route to L1 when:
- The problem statement suggests a clear proof technique (induction, coupling, Lyapunov, contraction, convexity argument)
- It asks to verify/show/prove something where the WHAT is concrete and the HOW is suggested by context
- The problem is to prove a specific inequality/bound where similar bounds exist in the literature
- Even if the full proof is hard, a single-shot agent can produce a meaningful partial result or identify the key obstruction
- The problem has ≤2 main technical challenges

Route to L2 when:
- Multiple proof strategies are plausible and worth trying in parallel
- The problem requires combining results from different sub-areas
- It asks to extend/generalize/improve a known result where the gap is clear but non-trivial
- The problem benefits from iterative exploration (try approach A, if stuck try B)
- The problem has 3-4 distinct technical challenges that can be attacked independently

Route to L3 when:
- The problem requires building up a library of intermediate facts before the main result
- No clear proof strategy exists — the problem itself acknowledges that approaches have failed
- It is a characterization/classification problem requiring systematic case analysis
- The problem explicitly needs new mathematical machinery that does not exist yet
- Previous work has tried and failed with standard techniques (stated in the problem)

IMPORTANT: Default to L1 or L2 unless there is strong evidence for L3. A problem being \"open\" does not mean L3 — it means nobody wrote it up yet. Most research problems have identifiable proof strategies even if executing them is non-trivial. L1/L2 agents producing a partial result or proof sketch is STILL VALUABLE OUTPUT.

Problem:
''' + content + '''

Respond in this exact format:
LEVEL: L1/L2/L3
REASON: <one sentence about why this tier's agents are best suited>'''

msg = {'model': 'gpt-5.4', 'messages': [{'role': 'user', 'content': prompt}], 'max_tokens': 150, 'temperature': 0}
print(json.dumps(msg))
")" 2>/dev/null || echo "")"

# Parse AI response
AI_LEVEL=""
AI_REASON=""
if [ -n "$AI_RESULT" ]; then
    eval "$(echo "$AI_RESULT" | python3 -c '
import sys, json, re
try:
    data = json.load(sys.stdin)
    text = data["choices"][0]["message"]["content"].strip()
    level_match = re.search(r"LEVEL:\s*(L[123])", text)
    reason_match = re.search(r"REASON:\s*(.+)", text)
    if level_match:
        print(f"AI_LEVEL=\"{level_match.group(1)}\"")
    if reason_match:
        reason = reason_match.group(1).replace("\"", "\\\"")[:200]
        print(f"AI_REASON=\"{reason}\"")
except Exception as e:
    print(f"# parse error: {e}", file=sys.stderr)
' 2>/dev/null)"
fi

# Fallback if AI fails
if [ -z "$AI_LEVEL" ]; then
    WORD_COUNT="$(echo "$CONTENT" | wc -w)"
    echo "  [fallback] AI unavailable, using heuristics (${WORD_COUNT}w)" >&2

    # Extract title for signal analysis
    TITLE="$(echo "$CONTENT" | grep -m1 "^#" | tr '[:upper:]' '[:lower:]')"

    # L3 signals (check first — highest priority for hard problems)
    IS_L3=false
    echo "$TITLE" | grep -qE "determine.*tight|determine.*asymptot|characterize|resolve|conjecture|asymptotic.*order|sharp.*lower|lower bound.*oracle|existence.*epsilon" && IS_L3=true
    echo "$TITLE" | grep -qE "prove.*np-hard|decide|uniqueness.*law|well-posedness" && IS_L3=true

    # L1 signals: only from title — "verify", "check", "confirm"
    IS_L1=false
    echo "$TITLE" | grep -qE "^# verify|^# check|^# confirm|^# validate|meets.*condition|satisfies.*condition" && IS_L1=true

    # L2 signals: "prove", "establish", "extend", "design", "achieve", "improve", "remove"
    IS_L2=false
    echo "$TITLE" | grep -qE "prove|establish|extend|design|achieve|improve|remove.*factor|convergence|bound.*for|find.*bound" && IS_L2=true

    # Priority: L3 > L1 > L2 > default L2
    if [ "$IS_L3" = true ]; then
        AI_LEVEL="L3"
        AI_REASON="fallback: title signals genuinely hard (tight bounds/characterization/conjecture)"
    elif [ "$IS_L1" = true ]; then
        AI_LEVEL="L1"
        AI_REASON="fallback: verification/checking problem — likely direct computation"
    elif [ "$IS_L2" = true ]; then
        AI_LEVEL="L2"
        AI_REASON="fallback: prove/establish/extend — non-trivial but known-technique territory"
    else
        AI_LEVEL="L2"
        AI_REASON="fallback: default medium"
    fi
fi

echo "  [ai] $AI_LEVEL — $AI_REASON" >&2
echo "$AI_LEVEL"
