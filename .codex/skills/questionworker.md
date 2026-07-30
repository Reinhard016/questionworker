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
