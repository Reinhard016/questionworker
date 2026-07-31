#!/bin/bash
set -euo pipefail

# =============================================================================
# bench.sh — 测试最大并发量
#
# 思路：逐步增加并发数，观察什么时候 API 开始限速或内存爆掉
#
# 用法：
#   ./bench.sh problems/L1_distributed_opt --start 5 --step 5 --max 50
#   ./bench.sh problems/L1_distributed_opt --estimate   # 仅估算，不实际跑
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
PROBLEM_INPUT=""
START=5
STEP=5
MAX=50
ESTIMATE_ONLY=false
TIMEOUT=300  # 短超时用于压测

usage() {
    cat <<'EOF'
Usage: ./bench.sh <problems_dir> [OPTIONS]

Test max concurrency: gradually increase parallel agents until hitting limits.

Options:
  --start N       Starting concurrency (default: 5)
  --step N        Increment per round (default: 5)
  --max N         Max concurrency to test (default: 50)
  --timeout N     Per-agent timeout for test (default: 300s)
  --estimate      Only estimate capacity from resources, don't run

Examples:
  ./bench.sh problems/L1_distributed_opt --start 10 --step 10 --max 100
  ./bench.sh problems/ --estimate
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --start) START="$2"; shift 2 ;;
        --step) STEP="$2"; shift 2 ;;
        --max) MAX="$2"; shift 2 ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --estimate) ESTIMATE_ONLY=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) PROBLEM_INPUT="$1"; shift ;;
    esac
done

# --- Resource estimation ---
estimate() {
    echo "╔══════════════════════════════════════════════╗"
    echo "║  Concurrency Capacity Estimation             ║"
    echo "╠══════════════════════════════════════════════╣"

    local cpus mem_gb mem_avail_gb disk_avail_gb
    cpus=$(nproc)
    mem_gb=$(awk '/MemTotal/ {printf "%d", $2/1048576}' /proc/meminfo)
    mem_avail_gb=$(awk '/MemAvailable/ {printf "%d", $2/1048576}' /proc/meminfo)
    disk_avail_gb=$(df / | tail -1 | awk '{printf "%d", $4/1048576}')

    echo "║"
    echo "║  Server specs:"
    echo "║    CPU cores:        $cpus"
    echo "║    RAM total:        ${mem_gb}GB"
    echo "║    RAM available:    ${mem_avail_gb}GB"
    echo "║    Disk available:   ${disk_avail_gb}GB"
    echo "║"

    # Each codex/claude session: ~200-400MB RAM, 1-2 CPU cores peak
    local mem_per_session=300  # MB conservative estimate
    local max_by_memory=$(( mem_avail_gb * 1024 / mem_per_session ))
    local max_by_cpu=$(( cpus * 2 ))  # codex is mostly IO-bound, can oversubscribe
    local max_by_disk=$(( disk_avail_gb * 1024 / 50 ))  # ~50MB log/output per session

    # API rate limit is usually the real bottleneck
    # Typical: 60-200 RPM for proxy endpoints
    local max_by_api=100  # conservative; depends on your proxy

    local recommended
    recommended=$max_by_memory
    [ $max_by_cpu -lt $recommended ] && recommended=$max_by_cpu
    [ $max_by_api -lt $recommended ] && recommended=$max_by_api
    # Leave 20% headroom
    recommended=$(( recommended * 80 / 100 ))

    echo "║  Limits:"
    echo "║    By memory (~${mem_per_session}MB/session):  $max_by_memory sessions"
    echo "║    By CPU (~IO-bound, 2x oversub):  $max_by_cpu sessions"
    echo "║    By disk (~50MB/session):          $max_by_disk sessions"
    echo "║    By API rate (estimated):          $max_by_api sessions"
    echo "║"
    echo "║  ★ Recommended max-concurrent:  $recommended"
    echo "║"
    echo "║  With 5 agents per problem:"
    echo "║    Max simultaneous problems:  $(( recommended / 5 ))"
    echo "║    → ./solve.sh <dir> --max-concurrent $recommended"
    echo "║"
    echo "╚══════════════════════════════════════════════╝"
}

estimate

if [ "$ESTIMATE_ONLY" = true ]; then
    exit 0
fi

if [ -z "$PROBLEM_INPUT" ]; then
    echo ""
    echo "To run the actual stress test, provide a problems directory:"
    echo "  ./bench.sh problems/L1_distributed_opt --start 10 --step 10 --max 80"
    exit 0
fi

# --- Stress test ---
echo ""
echo "Starting stress test: $START → $MAX (step $STEP)"
echo "Timeout per agent: ${TIMEOUT}s"
echo ""

eval "$(conda shell.bash hook)"
conda activate math-agents 2>/dev/null || true
source "$ROOT/config/keys.env" 2>/dev/null || true

BENCH_RESULT="$ROOT/results/bench_$(date +%m%d_%H%M)"
mkdir -p "$BENCH_RESULT"

for concurrent in $(seq "$START" "$STEP" "$MAX"); do
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "Testing: --max-concurrent $concurrent"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    # Kill any leftover sessions
    tmux kill-server 2>/dev/null || true
    sleep 2

    # Record baseline
    MEM_BEFORE=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
    TIME_START=$(date +%s)

    # Launch
    bash "$ROOT/solve.sh" "$PROBLEM_INPUT" \
        --max-concurrent "$concurrent" \
        --timeout "$TIMEOUT" \
        --agents reasflow 2>&1 | tail -5
    # Use reasflow only (fastest agent) for benchmarking

    # Wait for all to finish or timeout
    echo "  Waiting for completion (max ${TIMEOUT}s + 30s grace)..."
    WAIT_END=$(( $(date +%s) + TIMEOUT + 30 ))
    while [ "$(tmux ls 2>/dev/null | grep -c '^s-' || echo 0)" -gt 0 ]; do
        if [ "$(date +%s)" -gt "$WAIT_END" ]; then
            echo "  [TIMEOUT] Still running after grace period"
            break
        fi
        sleep 5
    done

    TIME_END=$(date +%s)
    MEM_AFTER=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
    DURATION=$(( TIME_END - TIME_START ))
    MEM_USED_MB=$(( (MEM_BEFORE - MEM_AFTER) / 1024 ))

    # Count successes/failures
    LATEST="$(readlink -f "$ROOT/results/latest" 2>/dev/null)"
    SUCCESS=0
    FAILED=0
    if [ -n "$LATEST" ]; then
        SUCCESS=$(find "$LATEST" -name ".exitcode" -exec cat {} \; 2>/dev/null | grep -c "^0$" || echo 0)
        FAILED=$(find "$LATEST" -name ".exitcode" -exec cat {} \; 2>/dev/null | grep -cv "^0$" || echo 0)
    fi

    # Check for API errors
    API_ERRORS=0
    if [ -n "$LATEST" ]; then
        API_ERRORS=$(grep -rl "rate.limit\|429\|Too Many Requests" "$LATEST"/*/reasflow/stdout.log 2>/dev/null | wc -l || echo 0)
    fi

    echo ""
    echo "  Results for concurrent=$concurrent:"
    echo "    Duration:     ${DURATION}s"
    echo "    Memory used:  ${MEM_USED_MB}MB peak"
    echo "    Success:      $SUCCESS"
    echo "    Failed:       $FAILED"
    echo "    API errors:   $API_ERRORS"
    echo ""

    # Log results
    echo "$concurrent,$DURATION,$MEM_USED_MB,$SUCCESS,$FAILED,$API_ERRORS" >> "$BENCH_RESULT/results.csv"

    # Stop if hitting limits
    if [ "$API_ERRORS" -gt 3 ]; then
        echo "  ★ API rate limit hit at concurrent=$concurrent"
        echo "  Recommended: --max-concurrent $(( concurrent - STEP ))"
        break
    fi
    if [ "$MEM_USED_MB" -gt $(( $(awk '/MemAvailable/ {print $2/1024}' /proc/meminfo | cut -d. -f1) * 80 / 100 )) ] 2>/dev/null; then
        echo "  ★ Memory pressure at concurrent=$concurrent (>${MEM_USED_MB}MB)"
        echo "  Recommended: --max-concurrent $(( concurrent - STEP ))"
        break
    fi
done

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Bench results saved to: $BENCH_RESULT/results.csv"
echo "Format: concurrent,duration_s,mem_mb,success,failed,api_errors"
echo ""
cat "$BENCH_RESULT/results.csv" | column -t -s','
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
