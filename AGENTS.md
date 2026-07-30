# Math Agents Pipeline

This is a multi-agent math proving pipeline. It deploys 5 autonomous proving agents (QED, Iteris, Rethlas, Danus, Reasflow) to solve mathematical problems in parallel.

## Primary Skill: QuestionWorker

When the user says "使用questionworker处理 <path>" or similar, follow the `questionworker` skill in `.codex/skills/questionworker.md`.

## Directory Layout

```
~/math-agents/
├── solve.sh          — dispatch problems to agents
├── status.sh         — check run status  
├── services.sh       — start/stop verifier services
├── run.sh            — one-command full pipeline
├── problems/         — problem sets (with profile.md subdirs)
├── results/          — output (latest/ symlink → most recent)
├── repos/            — cloned agent repositories
│   ├── QED/
│   ├── iteris/
│   ├── rethlas/
│   ├── Danus/
│   └── reasflow-dev/
├── CAM-Bench-OpenProblem-main/  — open problem collection
└── config/
    └── keys.env      — API credentials
```

## Important

- Always work from this directory (`~/math-agents/`)
- Activate conda env `math-agents` before running scripts
- Background services (rethlas verifier :8091, danus verifier :8090) must be running before dispatch
- API goes through `https://llmmelon.cloud/v1` proxy (not direct OpenAI)
