# QuestionWorker — 多智能体并行数学推理系统

一键启动 5 个数学推理 Agent 并行解题。给定问题清单 → 全部 Agent 同时开工 → 自动汇总结果。

支持在 Codex VSCode 插件中通过一句话触发（`questionworker` skill）。

## Agent 阵容

| Agent | 架构 | 来源 |
|-------|------|------|
| **QED** | 多步分解 + 文献调研 + 验证 | [proofQED/QED](https://github.com/proofQED/QED) |
| **Iteris** | 目标驱动研究循环 | [frenzymath/iteris](https://github.com/frenzymath/iteris) |
| **Rethlas** | 生成 + 验证双智能体 | [frenzymath/rethlas](https://github.com/frenzymath/rethlas) |
| **Danus** | 事实图记忆 + Worker 蜂群 | [frenzymath/Danus](https://github.com/frenzymath/Danus) |
| **Reasflow** | 学术论文写作流水线 | [sillyDaibo/reasflow-dev](https://github.com/sillyDaibo/reasflow-dev) |

## 目录结构

```
questionworker/
├── solve.sh              ← 核心：并行调度脚本
├── questionworker        ← 全自动管线（dispatch → monitor → judge）
├── services.sh           ← 后台验证服务管理
├── status.sh             ← 运行状态查看
├── setup.sh              ← 一键环境安装（含 Codex/Claude CLI）
├── config/
│   ├── keys.env.example  ← API 密钥模板
│   └── agents.yaml       ← Agent 参数配置
├── .codex/
│   ├── skills/questionworker.md  ← Codex skill（一句话触发）
│   └── agents/orchestrator.md    ← Codex agent 定义
├── problems/             ← 问题输入（每题一个目录，需自备）
└── results/              ← 运行结果输出
```

## 部署

### 前置要求

- Linux 服务器（推荐 32GB+ 内存）
- [Miniconda](https://docs.conda.io/en/latest/miniconda.html)
- tmux, git, ripgrep
- 一个 OpenAI-compatible API endpoint（官方或代理均可）

> **注意**：Codex CLI 和 Claude Code CLI 会由 `setup.sh` 自动安装到 conda 环境中，无需手动安装。  
> 如果你想在 VSCode 中使用 questionworker skill，还需额外安装 [Codex VSCode 插件](https://marketplace.visualstudio.com/items?itemName=openai.codex)。

### 1. 克隆本仓库

```bash
git clone https://github.com/Reinhard016/questionworker.git
cd questionworker
```

### 2. 运行安装脚本

```bash
bash setup.sh
```

该脚本会：
- 创建 `math-agents` conda 环境（Python 3.12 + Node.js 20）
- 安装 Codex CLI (`@openai/codex`) 和 Claude Code CLI (`@anthropic-ai/claude-code`)
- 克隆 5 个 Agent 仓库到 `repos/`
- 安装各 Agent 的 Python 依赖
- 运行 Danus 的 bootstrap
- 将 questionworker skill 安装到 Codex 全局 skills 目录

### 3. 配置 API 密钥

```bash
cp config/keys.env.example config/keys.env
vim config/keys.env   # 填入你的 API Key 和 Base URL
```

同时配置 Codex CLI 的 endpoint：

```bash
# ~/.codex/config.toml
model = "gpt-5.4"
openai_base_url = "https://your-proxy.example.com/v1"
```

### 4. 登录 CLI

```bash
conda activate math-agents
codex auth login      # 或者配置 ~/.codex/auth.json
claude login          # 如果使用 Claude Code
```

### 5. 验证安装

```bash
./services.sh start   # 启动验证服务
./solve.sh problems/your_problem/ --timeout 300 --dry-run
```

## 使用

### 方式一：命令行一键启动

```bash
cd ~/questionworker
conda activate math-agents
./services.sh start

# 全部问题 × 全部 Agent
./solve.sh problems/L1_distributed_opt

# 指定 Agent
./solve.sh problems/L1_distributed_opt --agents qed,danus,rethlas

# 限制并发（防止 API 限速）
./solve.sh problems/ --max-concurrent 20

# 预览（不实际启动）
./solve.sh problems/ --dry-run
```

### 方式二：Claude插件一句话触发

在 VSCode Claude 面板中（工作目录需在本仓库内），输入：

```
使用questionworker处理 problems/L1_distributed_opt
```

`questionworker` 会自动完成全流程：启动服务 → 派发任务 → 监控 → 评判 → 输出总结。

### 方式三：全自动管线（终端）

```bash
./questionworker problems/L1_distributed_opt --timeout 3600
```

等所有 Agent 跑完后，自动用 LLM 评判所有证明，输出：
- `results/latest/summary.md` — 总览表格
- `results/latest/<problem>/verdict.md` — 每题评审
- `results/latest/<problem>/proof_*.md` — 各 Agent 证明

## 查看结果

```bash
# 进度概览
./status.sh

# 看指定运行（支持模糊匹配）
./status.sh L1_0730

# 看某题所有证明
cat results/latest/q001_minibatch_unbiasedness/proof_*.md

# 实时跟踪
tail -f results/latest/<problem>/<agent>/stdout.log
```

结果目录按 `<问题集>_<日期>` 命名，`results/latest` 始终指向最新运行：

```
results/
├── latest -> L1_distributed_opt_0730
├── L1_distributed_opt_0730/
│   ├── _meta.json
│   ├── q001_minibatch_unbiasedness/
│   │   ├── proof_qed.md          ← 统一提取的证明
│   │   ├── proof_reasflow.md
│   │   ├── proof_iteris.md
│   │   ├── proof_danus.md
│   │   ├── proof_rethlas.md
│   │   ├── verdict.md            ← questionworker 的评审
│   │   ├── qed/stdout.log
│   │   ├── iteris/workspace/
│   │   ├── rethlas/output/
│   │   ├── danus/output/
│   │   └── reasflow/stdout.log
│   └── summary.md
└── L1_distributed_opt_0730b/     ← 同天第二次
```

## 错误反馈机制

当某个 Agent 运行出问题时，系统会通过以下方式反馈：

| 层级 | 机制 | 说明 |
|------|------|------|
| **实时** | `status.sh` 显示 `✗(exit_code)` | 非零退出码立即标记为失败 |
| **日志** | `<agent>/stdout.log` | 完整的 stdout/stderr，可定位具体报错 |
| **questionworker 模式** | 监控循环打印进度 | 每 60s 输出 `done/running` 计数 |
| **questionworker 评审** | `verdict.md` 标记缺失 | Judge 阶段会在 verdict 中标注哪些 agent 失败/无输出 |
| **Codex 插件内** | skill 返回最终状态 | 完成后告知用户哪些成功哪些失败 |

### 常见错误及表现

```bash
# 看所有失败的 agent
grep -r "." results/latest/*/.exitcode | grep -v ":0$"

# 看某个失败 agent 的报错
tail -50 results/latest/q001.../danus/stdout.log
```

| 退出码 | 含义 | 常见原因 |
|--------|------|----------|
| 0 | 成功 | — |
| 1 | Agent 内部错误 | 依赖缺失、配置错误 |
| 124 | 超时 | `--timeout` 太短，增大即可 |
| 137 | OOM killed | 内存不足，降低 `--max-concurrent` |

## 问题格式

每道题是一个目录，必须包含 `profile.md`：

```
problems/L1_distributed_opt/q001_minibatch_unbiasedness/
├── profile.md            ← 题目描述（必需）
├── obligations.json      ← 验证约束（可选）
├── reference_answer.tex  ← 参考答案（可选）
└── source.md             ← 来源信息（可选）
```

## 配置

### Agent 参数 (`config/agents.yaml`)

| 参数 | 说明 | 默认值 |
|------|------|--------|
| `qed.max_proof_attempts` | QED 最大尝试次数 | 8 |
| `rethlas.max_iterations` | Rethlas 生成-验证迭代上限 | 20 |
| `danus.workers` | Danus 工人数量和级别 | `high:3,xhigh:4` |

### 命令行参数

| 参数 | 说明 | 默认值 |
|------|------|--------|
| `--timeout` | 每个 Agent 最大运行时间 | 7200s (2h) |
| `--max-concurrent` | 最大并行会话数 | 不限 |
| `--agents` | 指定 Agent 列表 | `all` |

## 资源估算

| 规模 | 并行 sessions | 建议 |
|------|--------------|------|
| 1题 × 5 agents | 5 | 测试/快速对比 |
| 25题 × 5 agents | 125 | `--max-concurrent 20` |
| 35题 × 5 agents | 175 | `--max-concurrent 15`，需 32GB+ RAM |

每个 session 约 100-300MB 内存（Codex/Claude CLI 进程）。

## 日常工作流

```bash
# 早上：准备题目
mkdir -p problems/today && cp -r /path/to/new_problems/* problems/today/

# 一键启动
./services.sh start
./solve.sh problems/today/ --timeout 3600

# 白天偶尔看一眼
./status.sh

# 晚上：看结果
cat results/latest/summary.md
```

## 故障排除

| 问题 | 解决 |
|------|------|
| Codex 报 WebSocket 404 | 正常行为，会自动 fallback 到 HTTPS |
| Agent 退出码非0 | 查看 `<agent>/stdout.log` |
| API 限速 | 降低 `--max-concurrent` |
| rethlas 卡住 | 确认 `./services.sh status` 显示 verify 在跑 |
| iteris 报 "not a terminal" | 已用 `script` 模拟 tty |
| codex 命令找不到 | 确认已 `conda activate math-agents` |

## License

MIT
