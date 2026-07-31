---
name: questionworker
description: "Dispatch open math problems to 5 parallel proving agents, monitor, and summarize results."
---

# QuestionWorker

When the user says "使用questionworker处理 <path>" or "questionworker <path>", extract the path and run:

```bash
cd ~/math-agents && bash questionworker "<path>"
```

If the user specifies extra options (timeout, specific agents, max-concurrent), append them:

```bash
cd ~/math-agents && bash questionworker "<path>" --timeout 7200 --max-concurrent 10
```

The script handles everything autonomously:
1. Starts background verification services
2. Dispatches all 5 agents (QED, Iteris, Rethlas, Danus, Reasflow) in parallel
3. Monitors until all complete (polls every 60s)
4. Calls Codex to judge and compare all proofs
5. Writes verdict.md per problem + summary.md for the run

Results go to `~/math-agents/results/latest/`. Tell the user to check:
- `results/latest/summary.md` — overview table
- `results/latest/<problem>/verdict.md` — per-problem assessment
- `results/latest/<problem>/proof_*.md` — raw proofs from each agent

## Monitoring During Execution

While agents are running, periodically check for errors:

```bash
cd ~/math-agents && bash monitor.sh --once
```

If the monitor reports issues, notify the user immediately with:
- Which agent failed
- On which problem
- The error type (TIMEOUT / OOM / API error / internal crash)
- Suggested fix

Example alert:
```
⚠ ALERT: q003_average_gradient_variance/danus: FAILED (TIMEOUT)
   → Consider: ./solve.sh problems/q003... --agents danus --timeout 7200
```

## Quick Status Check

For a quick status overview without full monitoring:

```bash
cd ~/math-agents && bash status.sh
```

## Benchmarking

If the user asks about capacity or wants to test max concurrency:

```bash
cd ~/math-agents && bash bench.sh --estimate
cd ~/math-agents && bash bench.sh problems/<dir> --start 10 --step 10 --max 80
```
