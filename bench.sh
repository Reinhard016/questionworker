#!/bin/bash
set -euo pipefail

# =============================================================================
# bench.sh — 并发压测
#
# 目标：
# 1. 找到稳定的 max-concurrent 上限
# 2. 判断瓶颈更像 CPU、本机服务器资源，还是 API/token 吞吐
#
# 设计原则：
# - 保持简单：只依赖 bash + /proc + tmux
# - 保持可解释：每轮都记录资源采样和错误归因
# =============================================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
PROBLEM_INPUT=""
START=5
STEP=5
MAX=50
TIMEOUT=300
ESTIMATE_ONLY=false
AGENTS="all"
SAMPLE_INTERVAL=5

ALL_AGENTS=(qed iteris rethlas danus reasflow)
SELECTED_AGENTS=()
PROBLEM_COUNT=0
AGENT_COUNT=0
TOTAL_TASKS=0
CPU_COUNT=0
MEM_TOTAL_MB=0

usage() {
    cat <<'EOF'
Usage: ./bench.sh <problems_dir_or_file> [OPTIONS]

Benchmark stable concurrency and identify the likely bottleneck.

Options:
  --agents <list>      Comma-separated agent list (default: all)
                       Available: qed, iteris, rethlas, danus, reasflow
  --start N            Starting concurrency (default: 5)
  --step N             Increment per round (default: 5)
  --max N              Max concurrency to test (default: 50)
  --timeout N          Per-agent timeout in seconds (default: 300)
  --sample-interval N  Resource sampling interval in seconds (default: 5)
  --estimate           Only estimate capacity from local resources
  -h, --help           Show this help

Examples:
  ./bench.sh CAM-Bench-OpenProblem-main/open_problems --estimate
  ./bench.sh CAM-Bench-OpenProblem-main/open_problems --agents all --start 10 --step 10 --max 80
  ./bench.sh problems/L1_distributed_opt --agents reasflow --start 10 --step 10 --max 100
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agents) AGENTS="$2"; shift 2 ;;
        --start) START="$2"; shift 2 ;;
        --step) STEP="$2"; shift 2 ;;
        --max) MAX="$2"; shift 2 ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --sample-interval) SAMPLE_INTERVAL="$2"; shift 2 ;;
        --estimate) ESTIMATE_ONLY=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) PROBLEM_INPUT="$1"; shift ;;
    esac
done

resolve_agents() {
    local agent
    if [ "$AGENTS" = "all" ]; then
        SELECTED_AGENTS=("${ALL_AGENTS[@]}")
        return
    fi

    IFS=',' read -r -a SELECTED_AGENTS <<< "$AGENTS"
    for agent in "${SELECTED_AGENTS[@]}"; do
        case "$agent" in
            qed|iteris|rethlas|danus|reasflow) ;;
            *)
                echo "Unknown agent: $agent"
                echo "Available: ${ALL_AGENTS[*]}"
                exit 1
                ;;
        esac
    done
}

discover_problem_count() {
    local input="$1"
    local -a problems=()
    local d f

    [ -n "$input" ] || {
        echo 0
        return
    }

    if [ -d "$input" ]; then
        if [ -f "$input/profile.md" ]; then
            problems+=("$(realpath "$input")")
        else
            while IFS= read -r d; do
                problems+=("$d")
            done < <(find "$(realpath "$input")" -name "profile.md" -exec dirname {} \; | sort)

            if [ ${#problems[@]} -eq 0 ]; then
                while IFS= read -r f; do
                    problems+=("$f")
                done < <(find "$(realpath "$input")" -type f \( -name "*.md" -o -name "*.tex" \) ! -name "README.md" ! -name "index*" | sort)
            fi
        fi
    elif [ -f "$input" ]; then
        problems+=("$(realpath "$input")")
    fi

    echo "${#problems[@]}"
}

cleanup_agent_sessions() {
    local session
    while IFS= read -r session; do
        [ -n "$session" ] && tmux kill-session -t "$session" 2>/dev/null || true
    done < <(tmux ls 2>/dev/null | awk -F: '/^s-/{print $1}')
}

active_agent_sessions() {
    if tmux ls >/dev/null 2>&1; then
        tmux ls 2>/dev/null | awk -F: '/^s-/{count++} END {print count+0}'
    else
        echo 0
    fi
}

ensure_services() {
    local needs_service=false
    local agent
    for agent in "${SELECTED_AGENTS[@]}"; do
        case "$agent" in
            rethlas|danus) needs_service=true ;;
        esac
    done

    if [ "$needs_service" = true ]; then
        bash "$ROOT/services.sh" start >/dev/null 2>&1 || true
    fi
}

read_cpu_snapshot() {
    awk '/^cpu / {total=0; for (i=2; i<=NF; i++) total+=$i; idle=$5+$6; print total, idle}' /proc/stat
}

count_matching_logs() {
    local root_dir="$1"
    local pattern="$2"
    local count
    count="$(find "$root_dir" -name "stdout.log" -exec grep -Eil "$pattern" {} + 2>/dev/null || true)"
    if [ -z "$count" ]; then
        echo 0
    else
        printf '%s\n' "$count" | wc -l | tr -d ' '
    fi
}

estimate_wait_budget() {
    local total_tasks="$1"
    local concurrent="$2"
    local timeout="$3"
    local waves

    waves=$(( (total_tasks + concurrent - 1) / concurrent ))
    echo $(( waves * timeout + 90 ))
}

classify_bottleneck() {
    local api_errors="$1"
    local service_errors="$2"
    local oom_count="$3"
    local unfinished="$4"
    local max_cpu_pct="$5"
    local max_load_x100="$6"
    local min_mem_pct="$7"
    local max_swap_delta_mb="$8"

    if [ "$api_errors" -gt 0 ]; then
        if [ "$max_cpu_pct" -lt 85 ] && [ "$min_mem_pct" -gt 15 ] && [ "$max_swap_delta_mb" -lt 256 ]; then
            echo "token/api"
        else
            echo "mixed(token+local)"
        fi
        return
    fi

    if [ "$service_errors" -gt 0 ]; then
        echo "server/service"
        return
    fi

    if [ "$oom_count" -gt 0 ] || [ "$min_mem_pct" -lt 8 ] || { [ "$min_mem_pct" -lt 15 ] && [ "$max_swap_delta_mb" -gt 256 ]; }; then
        echo "server/memory"
        return
    fi

    if [ "$max_cpu_pct" -ge 90 ] || [ "$max_load_x100" -ge $(( CPU_COUNT * 150 )) ]; then
        echo "cpu"
        return
    fi

    if [ "$unfinished" -gt 0 ]; then
        if [ "$max_cpu_pct" -ge 85 ]; then
            echo "cpu"
        else
            echo "token/api-or-remote"
        fi
        return
    fi

    echo "stable"
}

is_stable_round() {
    local api_errors="$1"
    local service_errors="$2"
    local oom_count="$3"
    local unfinished="$4"
    local max_cpu_pct="$5"
    local min_mem_pct="$6"
    local max_swap_delta_mb="$7"

    if [ "$api_errors" -eq 0 ] &&
       [ "$service_errors" -eq 0 ] &&
       [ "$oom_count" -eq 0 ] &&
       [ "$unfinished" -eq 0 ] &&
       [ "$max_cpu_pct" -lt 95 ] &&
       [ "$min_mem_pct" -ge 10 ] &&
       [ "$max_swap_delta_mb" -lt 256 ]; then
        echo "yes"
    else
        echo "no"
    fi
}

estimate() {
    local mem_avail_gb disk_avail_gb
    local mem_per_session_mb=350
    local max_by_memory max_by_cpu max_by_disk max_by_api recommended

    mem_avail_gb=$(awk '/MemAvailable/ {printf "%d", $2/1048576}' /proc/meminfo)
    disk_avail_gb=$(df / | tail -1 | awk '{printf "%d", $4/1048576}')

    max_by_memory=$(( mem_avail_gb * 1024 / mem_per_session_mb ))
    max_by_cpu=$(( CPU_COUNT * 2 ))
    max_by_disk=$(( disk_avail_gb * 1024 / 50 ))
    max_by_api=100

    recommended=$max_by_memory
    if [ "$max_by_cpu" -lt "$recommended" ]; then
        recommended=$max_by_cpu
    fi
    if [ "$max_by_api" -lt "$recommended" ]; then
        recommended=$max_by_api
    fi
    recommended=$(( recommended * 80 / 100 ))

    echo "╔══════════════════════════════════════════════╗"
    echo "║  Concurrency Capacity Estimation             ║"
    echo "╠══════════════════════════════════════════════╣"
    echo "║"
    echo "║  Server specs:"
    echo "║    CPU cores:        $CPU_COUNT"
    echo "║    RAM total:        $(( MEM_TOTAL_MB / 1024 ))GB"
    echo "║    RAM available:    ${mem_avail_gb}GB"
    echo "║    Disk available:   ${disk_avail_gb}GB"
    echo "║"
    echo "║  Limits:"
    echo "║    By memory (~${mem_per_session_mb}MB/session):  $max_by_memory sessions"
    echo "║    By CPU (~IO-heavy, 2x oversub):       $max_by_cpu sessions"
    echo "║    By disk (~50MB/session):              $max_by_disk sessions"
    echo "║    By API rate (rough estimate):         $max_by_api sessions"
    echo "║"
    echo "║  Selected agents: ${SELECTED_AGENTS[*]}"
    if [ "$PROBLEM_COUNT" -gt 0 ]; then
        echo "║  Problems:        $PROBLEM_COUNT"
        echo "║  Total tasks:     $TOTAL_TASKS"
    fi
    echo "║"
    echo "║  ★ Starting recommendation: --max-concurrent $recommended"
    echo "║    Simultaneous problems at this level: $(( recommended / AGENT_COUNT ))"
    echo "║"
    echo "╚══════════════════════════════════════════════╝"
}

resolve_agents
AGENT_COUNT="${#SELECTED_AGENTS[@]}"
CPU_COUNT="$(nproc)"
MEM_TOTAL_MB="$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)"
PROBLEM_COUNT="$(discover_problem_count "$PROBLEM_INPUT")"
TOTAL_TASKS=$(( PROBLEM_COUNT * AGENT_COUNT ))

estimate

if [ "$ESTIMATE_ONLY" = true ]; then
    exit 0
fi

if [ -z "$PROBLEM_INPUT" ]; then
    echo ""
    echo "To run the actual benchmark, provide a problems directory or file."
    echo "Example: ./bench.sh CAM-Bench-OpenProblem-main/open_problems --agents all --start 10 --step 10 --max 80"
    exit 0
fi

if [ "$PROBLEM_COUNT" -eq 0 ]; then
    echo "Error: no problems found in $PROBLEM_INPUT"
    exit 1
fi

echo ""
echo "Starting benchmark"
echo "  problems:         $PROBLEM_COUNT"
echo "  agents:           ${SELECTED_AGENTS[*]}"
echo "  total tasks:      $TOTAL_TASKS"
echo "  concurrency:      $START -> $MAX (step $STEP)"
echo "  per-agent timeout ${TIMEOUT}s"
echo "  sample interval:  ${SAMPLE_INTERVAL}s"
echo ""

eval "$(conda shell.bash hook)"
conda activate math-agents 2>/dev/null || true
source "$ROOT/config/keys.env" 2>/dev/null || true
ensure_services

BENCH_RESULT="$ROOT/results/bench_$(date +%m%d_%H%M%S)"
mkdir -p "$BENCH_RESULT"

RESULTS_CSV="$BENCH_RESULT/results.csv"
SUMMARY_TXT="$BENCH_RESULT/summary.txt"

cat > "$RESULTS_CSV" <<'EOF'
concurrent,duration_s,completed,success,failed,unfinished,timeout_exit,oom_exit,api_error_logs,service_error_logs,cpu_avg_pct,cpu_max_pct,load1_max,mem_min_mb,mem_min_pct,swap_max_mb,swap_delta_max_mb,bottleneck,stable
EOF

LAST_STABLE=0
FIRST_UNSTABLE=0
FIRST_BOTTLENECK="stable"
FIRST_UNSTABLE_CPU_MAX=0
FIRST_UNSTABLE_MEM_MIN_PCT=0
FIRST_UNSTABLE_API_ERRORS=0
FIRST_UNSTABLE_SERVICE_ERRORS=0
FIRST_UNSTABLE_OOM=0
FIRST_UNSTABLE_UNFINISHED=0
FIRST_UNSTABLE_SWAP_DELTA=0

for concurrent in $(seq "$START" "$STEP" "$MAX"); do
    ROUND_DIR="$BENCH_RESULT/c${concurrent}"
    mkdir -p "$ROUND_DIR"
    SAMPLE_FILE="$ROUND_DIR/samples.csv"
    DISPATCH_LOG="$ROUND_DIR/dispatch.log"
    cat > "$SAMPLE_FILE" <<'EOF'
time,cpu_pct,load1,mem_avail_mb,mem_avail_pct,swap_used_mb,running_sessions
EOF

    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "Testing: --max-concurrent $concurrent"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    cleanup_agent_sessions
    sleep 2

    WAIT_BUDGET="$(estimate_wait_budget "$TOTAL_TASKS" "$concurrent" "$TIMEOUT")"
    echo "  Expected wall budget: ${WAIT_BUDGET}s"

    PREV_CPU_TOTAL=""
    PREV_CPU_IDLE=""
    CPU_SUM=0
    CPU_SAMPLES=0
    CPU_MAX=0
    LOAD1_MAX_X100=0
    LOAD1_MAX_STR="0.00"
    MEM_MIN_MB="$MEM_TOTAL_MB"
    MEM_MIN_PCT=100
    SWAP_MAX_MB=0
    SWAP_BASE_MB=0
    SWAP_DELTA_MAX_MB=0
    RUNNING_MAX=0

    sample_system() {
        local current_total current_idle total_delta idle_delta cpu_pct
        local load1_x100 load1_str mem_avail_mb mem_avail_pct
        local swap_total_mb swap_free_mb swap_used_mb running_sessions

        read -r current_total current_idle < <(read_cpu_snapshot)
        cpu_pct=0
        if [ -n "$PREV_CPU_TOTAL" ]; then
            total_delta=$(( current_total - PREV_CPU_TOTAL ))
            idle_delta=$(( current_idle - PREV_CPU_IDLE ))
            if [ "$total_delta" -gt 0 ]; then
                cpu_pct=$(( (100 * (total_delta - idle_delta)) / total_delta ))
            fi
        fi
        PREV_CPU_TOTAL="$current_total"
        PREV_CPU_IDLE="$current_idle"

        read -r load1_x100 load1_str < <(awk '{printf "%d %.2f\n", $1*100, $1}' /proc/loadavg)
        mem_avail_mb="$(awk '/MemAvailable/ {printf "%d", $2/1024}' /proc/meminfo)"
        mem_avail_pct=$(( mem_avail_mb * 100 / MEM_TOTAL_MB ))
        swap_total_mb="$(awk '/SwapTotal/ {printf "%d", $2/1024}' /proc/meminfo)"
        swap_free_mb="$(awk '/SwapFree/ {printf "%d", $2/1024}' /proc/meminfo)"
        swap_used_mb=$(( swap_total_mb - swap_free_mb ))
        if [ "$SWAP_BASE_MB" -eq 0 ]; then
            SWAP_BASE_MB="$swap_used_mb"
        fi
        local swap_delta_mb=0
        if [ "$swap_used_mb" -gt "$SWAP_BASE_MB" ]; then
            swap_delta_mb=$(( swap_used_mb - SWAP_BASE_MB ))
        fi
        running_sessions="$(active_agent_sessions)"

        echo "$(date '+%H:%M:%S'),$cpu_pct,$load1_str,$mem_avail_mb,$mem_avail_pct,$swap_used_mb,$running_sessions" >> "$SAMPLE_FILE"

        CPU_SUM=$(( CPU_SUM + cpu_pct ))
        CPU_SAMPLES=$(( CPU_SAMPLES + 1 ))
        if [ "$cpu_pct" -gt "$CPU_MAX" ]; then
            CPU_MAX="$cpu_pct"
        fi
        if [ "$load1_x100" -gt "$LOAD1_MAX_X100" ]; then
            LOAD1_MAX_X100="$load1_x100"
            LOAD1_MAX_STR="$load1_str"
        fi
        if [ "$mem_avail_mb" -lt "$MEM_MIN_MB" ]; then
            MEM_MIN_MB="$mem_avail_mb"
        fi
        if [ "$mem_avail_pct" -lt "$MEM_MIN_PCT" ]; then
            MEM_MIN_PCT="$mem_avail_pct"
        fi
        if [ "$swap_used_mb" -gt "$SWAP_MAX_MB" ]; then
            SWAP_MAX_MB="$swap_used_mb"
        fi
        if [ "$swap_delta_mb" -gt "$SWAP_DELTA_MAX_MB" ]; then
            SWAP_DELTA_MAX_MB="$swap_delta_mb"
        fi
        if [ "$running_sessions" -gt "$RUNNING_MAX" ]; then
            RUNNING_MAX="$running_sessions"
        fi
    }

    TIME_START="$(date +%s)"
    bash "$ROOT/solve.sh" "$PROBLEM_INPUT" \
        --max-concurrent "$concurrent" \
        --timeout "$TIMEOUT" \
        --agents "$AGENTS" \
        > "$DISPATCH_LOG" 2>&1

    WAIT_END=$(( $(date +%s) + WAIT_BUDGET ))
    WALL_TIMEOUT=0

    while true; do
        RUNNING_NOW="$(active_agent_sessions)"
        if [ "$RUNNING_NOW" -gt "$RUNNING_MAX" ]; then
            RUNNING_MAX="$RUNNING_NOW"
        fi

        if [ "$RUNNING_NOW" -eq 0 ]; then
            sample_system
            break
        fi

        if [ "$(date +%s)" -ge "$WAIT_END" ]; then
            WALL_TIMEOUT=1
            echo "  [TIMEOUT] Round exceeded ${WAIT_BUDGET}s wall budget"
            sample_system
            break
        fi

        sleep "$SAMPLE_INTERVAL"
        sample_system
    done

    if [ "$WALL_TIMEOUT" -eq 1 ]; then
        cleanup_agent_sessions
    fi

    TIME_END="$(date +%s)"
    DURATION="$(( TIME_END - TIME_START ))"
    LATEST="$(readlink -f "$ROOT/results/latest" 2>/dev/null || echo "")"

    SUCCESS=0
    FAILED=0
    TIMEOUT_EXIT=0
    OOM_EXIT=0
    API_ERRORS=0
    SERVICE_ERRORS=0

    if [ -n "$LATEST" ] && [ -d "$LATEST" ]; then
        EXIT_CODES="$(find "$LATEST" -name ".exitcode" -exec cat {} \; 2>/dev/null || true)"
        if [ -n "$EXIT_CODES" ]; then
            SUCCESS="$(printf '%s\n' "$EXIT_CODES" | grep -c '^0$' || true)"
            FAILED="$(printf '%s\n' "$EXIT_CODES" | grep -cv '^0$' || true)"
            TIMEOUT_EXIT="$(printf '%s\n' "$EXIT_CODES" | grep -c '^124$' || true)"
            OOM_EXIT="$(printf '%s\n' "$EXIT_CODES" | grep -c '^137$' || true)"
        fi

        API_ERRORS="$(count_matching_logs "$LATEST" '429|Too Many Requests|rate.limit|rate limit|requests per min|tokens per min|RESOURCE_EXHAUSTED|quota')"
        SERVICE_ERRORS="$(count_matching_logs "$LATEST" 'ECONNREFUSED|Connection refused|uvicorn.*error|address already in use|verification service.*(down|failed)|verifier.*(down|failed)')"
    fi

    COMPLETED=$(( SUCCESS + FAILED ))
    UNFINISHED=$(( TOTAL_TASKS - COMPLETED ))
    if [ "$UNFINISHED" -lt 0 ]; then
        UNFINISHED=0
    fi

    if [ "$CPU_SAMPLES" -gt 0 ]; then
        CPU_AVG=$(( CPU_SUM / CPU_SAMPLES ))
    else
        CPU_AVG=0
    fi

    BOTTLENECK="$(classify_bottleneck "$API_ERRORS" "$SERVICE_ERRORS" "$OOM_EXIT" "$UNFINISHED" "$CPU_MAX" "$LOAD1_MAX_X100" "$MEM_MIN_PCT" "$SWAP_DELTA_MAX_MB")"
    STABLE="$(is_stable_round "$API_ERRORS" "$SERVICE_ERRORS" "$OOM_EXIT" "$UNFINISHED" "$CPU_MAX" "$MEM_MIN_PCT" "$SWAP_DELTA_MAX_MB")"

    echo ""
    echo "  Results for concurrent=$concurrent"
    echo "    Duration:         ${DURATION}s"
    echo "    Completed tasks:  $COMPLETED/$TOTAL_TASKS"
    echo "    Success:          $SUCCESS"
    echo "    Failed:           $FAILED"
    echo "    Timeout exits:    $TIMEOUT_EXIT"
    echo "    OOM exits:        $OOM_EXIT"
    echo "    API error logs:   $API_ERRORS"
    echo "    Service errors:   $SERVICE_ERRORS"
    echo "    CPU avg/max:      ${CPU_AVG}% / ${CPU_MAX}%"
    echo "    Load1 max:        $LOAD1_MAX_STR"
    echo "    Min free RAM:     ${MEM_MIN_MB}MB (${MEM_MIN_PCT}%)"
    echo "    Max swap used:    ${SWAP_MAX_MB}MB"
    echo "    Max swap delta:   ${SWAP_DELTA_MAX_MB}MB"
    echo "    Bottleneck:       $BOTTLENECK"
    echo "    Stable:           $STABLE"
    echo ""

    echo "$concurrent,$DURATION,$COMPLETED,$SUCCESS,$FAILED,$UNFINISHED,$TIMEOUT_EXIT,$OOM_EXIT,$API_ERRORS,$SERVICE_ERRORS,$CPU_AVG,$CPU_MAX,$LOAD1_MAX_STR,$MEM_MIN_MB,$MEM_MIN_PCT,$SWAP_MAX_MB,$SWAP_DELTA_MAX_MB,$BOTTLENECK,$STABLE" >> "$RESULTS_CSV"

    if [ "$STABLE" = "yes" ]; then
        LAST_STABLE="$concurrent"
    elif [ "$FIRST_UNSTABLE" -eq 0 ]; then
        FIRST_UNSTABLE="$concurrent"
        FIRST_BOTTLENECK="$BOTTLENECK"
        FIRST_UNSTABLE_CPU_MAX="$CPU_MAX"
        FIRST_UNSTABLE_MEM_MIN_PCT="$MEM_MIN_PCT"
        FIRST_UNSTABLE_API_ERRORS="$API_ERRORS"
        FIRST_UNSTABLE_SERVICE_ERRORS="$SERVICE_ERRORS"
        FIRST_UNSTABLE_OOM="$OOM_EXIT"
        FIRST_UNSTABLE_UNFINISHED="$UNFINISHED"
        FIRST_UNSTABLE_SWAP_DELTA="$SWAP_DELTA_MAX_MB"
        break
    fi
done

SUMMARY_CONCLUSION=()
if [ "$FIRST_UNSTABLE" -gt 0 ]; then
    SUMMARY_CONCLUSION+=("Conclusion")
    SUMMARY_CONCLUSION+=("  Recommended max-concurrent: $LAST_STABLE")
    SUMMARY_CONCLUSION+=("  First unstable point:       $FIRST_UNSTABLE")
    SUMMARY_CONCLUSION+=("  Primary bottleneck:         $FIRST_BOTTLENECK")

    case "$FIRST_BOTTLENECK" in
        token/api)
            SUMMARY_CONCLUSION+=("  Why: API-limit style errors appeared before local CPU/memory pressure became dominant.")
            ;;
        mixed\(token+local\))
            SUMMARY_CONCLUSION+=("  Why: API-limit errors appeared together with noticeable local resource pressure.")
            ;;
        cpu)
            SUMMARY_CONCLUSION+=("  Why: CPU/load hit the configured threshold before API/service failures dominated.")
            ;;
        server/memory)
            SUMMARY_CONCLUSION+=("  Why: OOM, low free RAM, or swap growth crossed the configured threshold.")
            ;;
        server/service)
            SUMMARY_CONCLUSION+=("  Why: verifier/service-style errors appeared in agent logs.")
            ;;
        token/api-or-remote)
            SUMMARY_CONCLUSION+=("  Why: tasks stopped finishing cleanly without strong local CPU/memory pressure, suggesting remote/API-side drag.")
            ;;
        *)
            SUMMARY_CONCLUSION+=("  Why: the round failed the stability checks at this concurrency.")
            ;;
    esac

    SUMMARY_CONCLUSION+=("  Evidence: api_errors=$FIRST_UNSTABLE_API_ERRORS, service_errors=$FIRST_UNSTABLE_SERVICE_ERRORS, oom=$FIRST_UNSTABLE_OOM, unfinished=$FIRST_UNSTABLE_UNFINISHED, cpu_max=${FIRST_UNSTABLE_CPU_MAX}%, min_free_ram=${FIRST_UNSTABLE_MEM_MIN_PCT}%, swap_delta=${FIRST_UNSTABLE_SWAP_DELTA}MB")
else
    SUMMARY_CONCLUSION+=("Conclusion")
    SUMMARY_CONCLUSION+=("  Stable max-concurrent found so far: $MAX")
    SUMMARY_CONCLUSION+=("  No unstable point was reached in this run.")
    SUMMARY_CONCLUSION+=("  Recommendation: probe above $MAX if you want to find the real ceiling.")
fi

{
    echo "Benchmark summary"
    echo "  problems:          $PROBLEM_COUNT"
    echo "  agents:            ${SELECTED_AGENTS[*]}"
    echo "  total tasks:       $TOTAL_TASKS"
    echo "  last stable:       $LAST_STABLE"
    if [ "$FIRST_UNSTABLE" -gt 0 ]; then
        echo "  first unstable:    $FIRST_UNSTABLE"
        echo "  likely bottleneck: $FIRST_BOTTLENECK"
        echo "  recommendation:    use --max-concurrent $LAST_STABLE"
    else
        echo "  first unstable:    not reached up to $MAX"
        echo "  likely bottleneck: not reached"
        echo "  recommendation:    you can probe above $MAX"
    fi
    echo ""
    echo "Artifacts"
    echo "  summary: $SUMMARY_TXT"
    echo "  csv:     $RESULTS_CSV"
    echo "  samples: $BENCH_RESULT/c*/samples.csv"
    echo ""
    printf '%s\n' "${SUMMARY_CONCLUSION[@]}"
} > "$SUMMARY_TXT"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
cat "$SUMMARY_TXT"
echo ""
echo "Detailed results:"
column -t -s',' "$RESULTS_CSV"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
