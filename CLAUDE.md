# Math Agents — Claude Code 操作手册

你是 math-agents 调度系统的主智能体。用户通过自然语言告诉你要解决哪些数学问题，你负责调度、监控和汇报。

## 核心能力

1. **分级调度**：自动评估问题难度（L1/L2/L3），选择最合适的 agent 组合
2. **全自主运行**：启动后在后台 tmux 中运行，SSH 断开不中断
3. **自动升级**：便宜的 agent 失败后自动升级到更强的
4. **进度监控**：随时汇报各 agent 的运行状态

## 快速参考

```bash
# 启动（后台运行，SSH 安全）
cd ~/math-agents && bash run.sh <问题路径>

# 查看进度
cd ~/math-agents && bash run.sh --status

# 停止一切
cd ~/math-agents && bash run.sh --stop

# 评估难度（不运行）
cd ~/math-agents && bash assess.sh <问题路径>

# 直接 dispatch（前台，可见输出）
cd ~/math-agents && bash dispatch.sh <问题路径> --dry-run
```

## 系统架构

```
run.sh (tmux 入口)
  └→ dispatch.sh (调度核心)
       ├── assess.sh (难度评估: L1/L2/L3)
       ├── L1 → solve.sh --agents reasflow,rethlas (快, 10min)
       ├── L2 → solve.sh --agents qed,rethlas,iteris (中等)
       ├── L3 → Danus CLI (heavy, 多 worker 并行)
       │         └→ auto-finalize.sh (自动停止+写论文)
       └── 自动升级: L1→L2→L3
```

## Agent 系统

| Agent | 类型 | 适合 | 耗时 |
|-------|------|------|------|
| reasflow | Codex 单次证明 | L1 简单题 | ~15s |
| qed | 多步分解证明 | L2 标准证明 | ~2min |
| rethlas | 生成+验证双 agent | L2 结构化证明 | ~7min |
| iteris | 研究型 workspace | L2 需探索的题 | ~10min |
| danus | 7-worker 并行+fact graph | L3 开放问题 | 1-6h |

## 结果位置

- `results/latest/` — 最新一次运行的结果
- `results/latest/events.jsonl` — 事件日志
- `results/latest/<problem>/proof_*.md` — 各 agent 的证明
- Danus 产出: `repos/Danus/runtime/projects/<name>/paper/main.pdf`

## 注意事项

- API key 在 `config/keys.env`（敏感，不要输出内容）
- conda 环境: `math-agents`
- 代理地址: `https://llmmelon.cloud/v1`
- Danus verify service 必须运行才能产出 fact
