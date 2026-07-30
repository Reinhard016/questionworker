# Math Agents — 多智能体并行数学推理系统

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
math-agents/
├── solve.sh              ← 核心：并行调度脚本
├── questionworker        ← 全自动管线（dispatch → monitor → judge）
├── services.sh           ← 后台验证服务管理
├── status.sh             ← 运行状态查看
├── setup.sh              ← 一键环境安装
├── config/
│   ├── keys.env.example  ← API 密钥模板
│   └── agents.yaml       ← Agent 参数配置
├── .codex/
│   ├── skills/questionworker.md  ← Codex skill（一句话触发）
│   └── agents/orchestrator.md    ← Codex agent 定义
├── problems/             ← 问题输入（每题一个目录）
└── results/              ← 运行结果输出
```

## 部署

### 前置要求

- Linux 服务器（推荐 32GB+ 内存）
- [Miniconda](https://docs.conda.io/en/latest/miniconda.html)
- [Codex CLI](https://github.com/openai/codex) (`npm install -g @openai/codex`)
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`npm install -g @anthropic-ai/claude-code`)
- tmux, git, ripgrep, Node.js 20+

### 1. 克隆本仓库

```bash
git clone https://github.com/YOUR_USER/math-agents.git
cd math-agents
```

### 2. 运行安装脚本

```bash
bash setup.sh
```

该脚本会：
- 创建 `math-agents` conda 环境（Python 3.11）
- 克隆 5 个 Agent 仓库到 `repos/`
- 安装各 Agent 的 Python 依赖
- 运行 Danus 的 bootstrap

### 3. 配置 API 密钥

```bash
cp config/keys.env.example config/keys.env
# 编辑 keys.env，填入你的 API Key 和 Base URL
```

如果使用 OpenAI-compatible 代理（如自建中转），同时配置 Codex CLI：

```bash
# ~/.codex/config.toml
model = "gpt-5.4"
openai_base_url = "https://your-proxy.example.com/v1"
```

### 4. 验证安装

```bash
conda activate math-agents
bash services.sh start        # 启动验证服务
bash solve.sh problems/L1_distributed_opt/q001_minibatch_unbiasedness --timeout 300 --dry-run
```

## 使用

### 方式一：命令行一键启动

```bash
cd ~/math-agents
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

### 方式二：Codex 插件一句话触发

在 VSCode 的 Codex 面板中输入：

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
| `--agents` | 指定 Agent | `all` |

## 资源估算

| 规模 | 并行 sessions | 建议 |
|------|--------------|------|
| 1题 × 5 agents | 5 | 测试/快速对比 |
| 25题 × 5 agents | 125 | `--max-concurrent 20` |
| 35题 × 5 agents | 175 | `--max-concurrent 15`，需 32GB+ RAM |

每个 session 约 100-300MB 内存（Codex/Claude CLI 进程）。

## 日常工作流

```bash
# 早上：挑题目
cp -r problems/L2_distributed_opt/q00{1,2,3}* today/

# 一键启动
./services.sh start
./solve.sh today/ --timeout 3600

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

## 实测

在 `q001_minibatch_unbiasedness`（简单题）上的表现：

| Agent | 耗时 | 结果 |
|-------|------|------|
| QED | ~77s | 识别为 EASY，直接出证明 |
| Reasflow | ~15s | codex exec 一次出证明 |
| Danus | ~20s | 4 workers 启动并行证明 |
| Iteris | ~3min | Codex 内部迭代 |
| Rethlas | ~10min | 多轮 gen-verify |

生产建议：`--timeout 7200`（默认）对所有 Agent 和难度足够。

## License

MIT
