---
name: dispatch
description: "自然语言调度数学问题到分级 agent 系统。支持：启动调度、查看进度、停止、升级。SSH 断开后继续运行。"
---

# Dispatch — 全自主数学问题调度

当用户想要解决数学问题时，使用此 skill。支持自然语言触发。

## 触发词

- "解决这个问题 <path>"、"处理 <path>"、"跑一下 <path>"
- "dispatch <path>"、"调度 <path>"
- "questionworker <path>"（兼容旧命令）
- "用 Danus 跑"、"启动 L3"

## 启动调度

提取问题路径，运行：

```bash
cd ~/math-agents && bash run.sh "<path>"
```

如果用户指定了级别：
```bash
cd ~/math-agents && bash run.sh "<path>" --level L3 --deadline 6
```

如果用户说"简单题"或"直接证明"：
```bash
cd ~/math-agents && bash run.sh "<path>" --level L1
```

如果用户说"不要升级"或"只用便宜的"：
```bash
cd ~/math-agents && bash run.sh "<path>" --no-escalate
```

调度启动后告诉用户：
- 系统在后台 tmux session 中运行
- SSH 断开后不影响
- 可以用 `./run.sh --status` 或 `./run.sh --attach` 查看

## 查看进度

当用户问"怎么样了"、"进度"、"status"时：

```bash
cd ~/math-agents && bash run.sh --status
```

更详细的事件日志：
```bash
cat ~/math-agents/results/latest/events.jsonl | tail -20
```

如果有 Danus L3 项目在跑，也检查：
```bash
cd ~/math-agents/repos/Danus && conda run -n math-agents python -m danus.orchestration status <project> 2>/dev/null
```

## 停止

当用户说"停止"、"停掉"、"kill"时：

```bash
cd ~/math-agents && bash run.sh --stop
```

## 查看结果

当用户说"结果在哪"、"看看产出"时：

```bash
ls ~/math-agents/results/latest/
cat ~/math-agents/results/latest/events.jsonl | grep completed
find ~/math-agents/results/latest/ -name "proof_*.md" -o -name "paper.pdf"
```

## 评估难度（不运行）

当用户说"评估一下难度"、"这个题难不难"时：

```bash
cd ~/math-agents && bash assess.sh "<path>"
```

## 分级说明

向用户解释时用：
- **L1**（简单）：reasflow + rethlas 并行，~10min，first success stops both
- **L2**（中等）：qed + rethlas + iteris 并行，~1小时，中等消耗
- **L3**（困难/开放问题）：Danus 7-worker 并行证明系统，4小时+，高消耗但产出最强

自动升级：L1 失败 → L2 → L3（除非用户说 --no-escalate）