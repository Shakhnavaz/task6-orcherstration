#!/usr/bin/env bash
# run_tests.sh — запускает сценарии нагрузки для single и cluster конфигураций
# Использует Docker-образ locustio/locust (подтягивается автоматически).
#
# Использование:
#   bash locust/run_tests.sh                   # авто-определение IP
#   SINGLE_PORT=80 CLUSTER_PORT=81 bash locust/run_tests.sh
#
# Результаты сохраняются в locust/results/single/ и locust/results/cluster/

set -euo pipefail

LOCUST_IMAGE="locustio/locust"
LOCUST_DIR="$(cd "$(dirname "$0")" && pwd)"

# Determine host IP (skip loopback and docker bridge addresses)
HOST_IP="${HOST_IP:-$(ip addr show | grep "inet " | grep -v "127\.0\." | awk '{print $2}' | cut -d/ -f1 | head -1)}"
SINGLE_PORT="${SINGLE_PORT:-80}"
CLUSTER_PORT="${CLUSTER_PORT:-80}"

echo "Host IP : ${HOST_IP}"
echo "Single  : http://${HOST_IP}:${SINGLE_PORT}"
echo "Cluster : http://${HOST_IP}:${CLUSTER_PORT}"
echo ""

mkdir -p "${LOCUST_DIR}/results/single" "${LOCUST_DIR}/results/cluster"

run_scenario() {
    local target="$1"          # single | cluster
    local scenario="$2"        # sanity | workload | stress | stability
    local user_class="$3"      # CounterLightUser | CounterHeavyUser | CounterStressUser
    local host="$4"
    local users="$5"
    local spawn_rate="$6"
    local run_time="$7"

    local output_prefix="${LOCUST_DIR}/results/${target}/${scenario}"

    echo "================================================================"
    echo "  TARGET: ${target^^}  |  SCENARIO: ${scenario}"
    echo "  class=${user_class}  users=${users}  spawn=${spawn_rate}/s  time=${run_time}"
    echo "================================================================"

    docker run --rm \
        --network host \
        -v "${LOCUST_DIR}:/locust" \
        "${LOCUST_IMAGE}" \
        -f "/locust/locustfile.py" \
        --headless \
        --host "${host}" \
        --users "${users}" \
        --spawn-rate "${spawn_rate}" \
        --run-time "${run_time}" \
        --csv "${output_prefix}" \
        --csv-full-history \
        --only-summary \
        "${user_class}" \
        2>&1 | tee "${output_prefix}_log.txt"

    echo "  -> Saved: ${output_prefix}_stats.csv"
    echo ""
}

# ── SINGLE instance (port ${SINGLE_PORT}) ─────────────────────────────────────
SINGLE_HOST="http://${HOST_IP}:${SINGLE_PORT}"

run_scenario single sanity    CounterLightUser  "${SINGLE_HOST}"  5   2   30s
run_scenario single workload  CounterHeavyUser  "${SINGLE_HOST}"  20  5   60s
run_scenario single stress    CounterStressUser "${SINGLE_HOST}"  100 20  60s
run_scenario single stability CounterHeavyUser  "${SINGLE_HOST}"  30  5   180s

# ── CLUSTER (4 replicas, port ${CLUSTER_PORT}) ────────────────────────────────
CLUSTER_HOST="http://${HOST_IP}:${CLUSTER_PORT}"

run_scenario cluster sanity    CounterLightUser  "${CLUSTER_HOST}"  5   2   30s
run_scenario cluster workload  CounterHeavyUser  "${CLUSTER_HOST}"  20  5   60s
run_scenario cluster stress    CounterStressUser "${CLUSTER_HOST}"  100 20  60s
run_scenario cluster stability CounterHeavyUser  "${CLUSTER_HOST}"  30  5   180s

echo "All scenarios complete."
echo "Results in: locust/results/single/  and  locust/results/cluster/"
