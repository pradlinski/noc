#!/usr/bin/env bash

set -u

PASS=0
WARN=0
FAIL=0

pass() {
    printf "[PASS] %s\n" "$1"
    PASS=$((PASS + 1))
}

warn() {
    printf "[WARN] %s\n" "$1"
    WARN=$((WARN + 1))
}

fail() {
    printf "[FAIL] %s\n" "$1"
    FAIL=$((FAIL + 1))
}

check_service() {
    local service="$1"

    if systemctl is-active --quiet "$service"; then
        pass "systemd service: $service"
    else
        fail "systemd service: $service"
    fi
}

check_url() {
    local description="$1"
    local url="$2"

    if curl -fsS --max-time 5 "$url" >/dev/null 2>&1; then
        pass "$description"
    else
        fail "$description"
    fi
}

echo
echo "========================================"
echo " NOC Stack Validation"
echo " $(date)"
echo "========================================"
echo

echo "--- Systemd services ---"

for svc in \
    noc-network.service \
    grafana-volume.service \
    grafana.service \
    prometheus-volume.service \
    prometheus.service \
    node-exporter.service \
    gnmic.service
do
    check_service "$svc"
done

echo
echo "--- Podman containers ---"

for container in \
    grafana \
    prometheus \
    node-exporter \
    gnmic
do
    if sudo podman container exists "$container"; then
        state="$(sudo podman inspect \
            --format '{{.State.Status}}' "$container" 2>/dev/null)"

        if [[ "$state" == "running" ]]; then
            pass "container: $container"
        else
            fail "container: $container ($state)"
        fi
    else
        fail "container: $container (not found)"
    fi
done

echo
echo "--- NOC network ---"

if sudo podman network exists noc; then
    pass "Podman network: noc"
else
    fail "Podman network: noc"
fi

echo
echo "--- Application endpoints ---"

check_url \
    "Grafana API health" \
    "http://192.168.3.12:3001/api/health"

check_url \
    "Prometheus ready" \
    "http://192.168.3.12:9091/-/ready"

check_url \
    "Node Exporter metrics" \
    "http://192.168.3.12:9100/metrics"

echo
echo "--- Prometheus targets ---"

TARGET_JSON="$(
    curl -fsS --max-time 5 \
        http://192.168.3.12:9091/api/v1/targets \
        2>/dev/null
)"

if [[ -n "$TARGET_JSON" ]]; then
    python3 - <<'PY' <<<"$TARGET_JSON"
import json
import sys

data = json.load(sys.stdin)

targets = data.get("data", {}).get("activeTargets", [])

for target in targets:
    job = target.get("labels", {}).get("job", "?")
    health = target.get("health", "?")
    url = target.get("scrapeUrl", "?")
    print(f"{job:20} {health:6} {url}")
PY

    for job in prometheus node-exporter gnmic; do
        if python3 - "$job" <<<"$TARGET_JSON" <<'PY'
import json
import sys

job = sys.argv[1]
data = json.load(sys.stdin)

for target in data.get("data", {}).get("activeTargets", []):
    if (
        target.get("labels", {}).get("job") == job
        and target.get("health") == "up"
    ):
        sys.exit(0)

sys.exit(1)
PY
        then
            pass "Prometheus target: $job"
        else
            fail "Prometheus target: $job"
        fi
    done
else
    fail "Unable to query Prometheus targets"
fi

echo
echo "--- gNMIc metrics ---"

GNMI_METRICS="$(
    sudo podman exec prometheus \
        wget -qO- http://gnmic:9804/metrics \
        2>/dev/null
)"

if [[ -n "$GNMI_METRICS" ]]; then
    pass "gNMIc Prometheus endpoint"

    if grep -q 'source="fgvm36"' <<<"$GNMI_METRICS"; then
        pass "FortiGate fgvm36 telemetry"
    else
        fail "FortiGate fgvm36 telemetry"
    fi

    for subscription in \
        port1-state \
        port2-state \
        port3-state \
        cpu-state \
        mem-state \
        fos-state
    do
        if grep -q \
            "subscription_name=\"$subscription\"" \
            <<<"$GNMI_METRICS"
        then
            pass "subscription: $subscription"
        else
            warn "subscription not currently exported: $subscription"
        fi
    done
else
    fail "gNMIc Prometheus endpoint"
fi

echo
echo "--- Prometheus stored telemetry ---"

QUERY_URL="http://192.168.3.12:9091/api/v1/query"

check_prom_query() {
    local description="$1"
    local query="$2"

    result="$(
        curl -fsSG \
            --max-time 5 \
            --data-urlencode "query=$query" \
            "$QUERY_URL" \
            2>/dev/null
    )"

    if python3 - <<'PY' <<<"$result"
import json
import sys

try:
    data = json.load(sys.stdin)
    result = data.get("data", {}).get("result", [])
    sys.exit(0 if result else 1)
except Exception:
    sys.exit(1)
PY
    then
        pass "$description"
    else
        fail "$description"
    fi
}

check_prom_query \
    "Prometheus interface telemetry" \
    'interfaces_interface_state_counters_in_octets{source="fgvm36"}'

check_prom_query \
    "Prometheus CPU telemetry" \
    'system_cpus_cpu_state_total_instant{source="fgvm36"}'

check_prom_query \
    "Prometheus memory telemetry" \
    'system_memory_state_used{source="fgvm36"}'

echo
echo "--- Persistent storage ---"

PROM_PATH="/var/lib/containers/storage/volumes/prometheus-data/_data"

if [[ -d "$PROM_PATH" ]]; then
    usage="$(sudo du -sh "$PROM_PATH" 2>/dev/null | awk '{print $1}')"
    pass "Prometheus TSDB present ($usage)"
else
    fail "Prometheus TSDB volume"
fi

echo
echo "========================================"
echo " Summary"
echo "========================================"
printf "PASS: %d\n" "$PASS"
printf "WARN: %d\n" "$WARN"
printf "FAIL: %d\n" "$FAIL"
echo

if (( FAIL > 0 )); then
    exit 2
elif (( WARN > 0 )); then
    exit 1
else
    exit 0
fi
