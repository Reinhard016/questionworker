#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
CONDA_ENV="math-agents"

echo "============================================"
echo "  Math Agents — Unified Setup"
echo "============================================"
echo ""

# --- 1. Create conda environment with Python + Node ---
if conda env list | grep -q "^${CONDA_ENV} "; then
    echo "[OK] Conda env '${CONDA_ENV}' already exists"
else
    echo "[*] Creating conda env '${CONDA_ENV}' (Python 3.12 + Node 20)..."
    conda create -n "$CONDA_ENV" python=3.12 nodejs=20 -y
fi

# Activate for the rest of the script
eval "$(conda shell.bash hook)"
conda activate "$CONDA_ENV"

echo "[OK] Python: $(python --version)"
echo "[OK] Node: $(node --version)"
echo "[OK] npm: $(npm --version)"
echo ""

# --- 2. Install CLI tools ---
echo "[*] Installing Codex CLI..."
if command -v codex &>/dev/null; then
    echo "[OK] Codex CLI already installed"
else
    npm install -g @openai/codex
fi

echo "[*] Installing Claude Code CLI..."
if command -v claude &>/dev/null; then
    echo "[OK] Claude Code CLI already installed"
else
    npm install -g @anthropic-ai/claude-code
fi

echo ""

# --- 3. Clone repositories ---
echo "[*] Cloning/updating repositories..."
clone_or_pull() {
    local url="$1" dir="$2"
    if [ -d "$ROOT/repos/$dir/.git" ]; then
        echo "  [OK] $dir (already cloned)"
        git -C "$ROOT/repos/$dir" pull --ff-only 2>/dev/null || true
    else
        echo "  [*] Cloning $dir..."
        git clone "$url" "$ROOT/repos/$dir"
    fi
}

clone_or_pull "https://github.com/proofQED/QED.git" "QED"
clone_or_pull "https://github.com/frenzymath/iteris.git" "iteris"
clone_or_pull "https://github.com/frenzymath/rethlas.git" "rethlas"
clone_or_pull "https://github.com/frenzymath/Danus.git" "Danus"
clone_or_pull "https://github.com/sillyDaibo/reasflow-dev.git" "reasflow-dev"

echo ""

# --- 4. Install Python dependencies ---
echo "[*] Installing Python dependencies..."

# iteris
echo "  [*] iteris..."
pip install -e "$ROOT/repos/iteris" -q

# Danus (with all extras)
echo "  [*] Danus..."
pip install -e "$ROOT/repos/Danus[dev]" -q

# rethlas verification service
echo "  [*] rethlas verification service..."
pip install -r "$ROOT/repos/rethlas/agents/verification/requirements.txt" -q 2>/dev/null || true

# QED
echo "  [*] QED..."
if [ -f "$ROOT/repos/QED/code/requirements.txt" ]; then
    pip install -r "$ROOT/repos/QED/code/requirements.txt" -q
fi

echo ""

# --- 5. Config template ---
if [ ! -f "$ROOT/config/keys.env" ]; then
    echo "[*] Creating config template at config/keys.env"
    cat > "$ROOT/config/keys.env" <<'EOF'
# Math Agents — API Keys
# Fill these in before running solve.sh

# OpenAI (required for Codex CLI)
OPENAI_API_KEY=

# Anthropic (required for Claude Code, QED claude mode)
ANTHROPIC_API_KEY=

# Google Gemini (optional, for QED gemini mode)
GEMINI_API_KEY=
EOF
    echo "  [!] IMPORTANT: Edit config/keys.env with your API keys!"
else
    echo "[OK] config/keys.env already exists"
fi

# --- 6. Install questionworker Codex skill globally ---
echo "[*] Installing questionworker skill to Codex..."
CODEX_SKILLS="$HOME/.codex/skills"
mkdir -p "$CODEX_SKILLS"
if [ -f "$ROOT/.codex/skills/questionworker.md" ]; then
    cp "$ROOT/.codex/skills/questionworker.md" "$CODEX_SKILLS/questionworker.md"
    echo "[OK] Skill installed to $CODEX_SKILLS/questionworker.md"
fi
echo ""

# --- 7. Run Danus bootstrap ---
echo "[*] Running Danus bootstrap..."
if [ -f "$ROOT/repos/Danus/scripts/bootstrap.sh" ]; then
    cd "$ROOT/repos/Danus"
    bash scripts/bootstrap.sh 2>&1 | tail -5
    cd "$ROOT"
    echo "[OK] Danus bootstrapped"
fi
echo ""

# --- 8. Fix QED conda env reference ---
if [ -f "$ROOT/repos/QED/run.sh" ]; then
    sed -i "s/conda run -n agent/conda run -n $CONDA_ENV/" "$ROOT/repos/QED/run.sh"
    echo "[OK] QED run.sh patched to use conda env '$CONDA_ENV'"
fi

echo ""
echo "============================================"
echo "  Setup complete!"
echo "============================================"
echo ""
echo "Next steps:"
echo "  1. cp config/keys.env.example config/keys.env && vim config/keys.env"
echo "  2. Configure Codex endpoint: vim ~/.codex/config.toml"
echo "  3. conda activate $CONDA_ENV"
echo "  4. ./services.sh start"
echo "  5. ./solve.sh problems/your_problem/ --dry-run"
echo ""
echo "For Codex VSCode plugin usage:"
echo "  Open this directory in VSCode, then type in Codex panel:"
echo "  '使用questionworker处理 problems/your_problem/'"
echo ""