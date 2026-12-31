```bash
#!/usr/bin/env bash

#
# validate-noc.sh
#
# Validate the operational state of the NOC monitoring stack.
#
# Components checked:
#   - Podman/Quadlet services
#   - Podman containers
#   - NOC container network
#   - Grafana
#   - Prometheus
#   - Node Exporter
#   - gNMIc
#   - Prometheus scrape targets
#   - FortiGate gNMI telemetry
#   - Prometheus stored telemetry
#   - Prometheus persistent TSDB
#
# Exit codes:
#   0 = all checks passed
#   1 = warnings present, no failures
#   2 = one or more failures
#

set -u

PASS=0
WARN=0
FAIL=0

PROMETHEUS_URL="http://192.168.3.12:9091"
GRAFANA_URL="http://192.168.3.12:3001"
NODE_EXPORTER_URL="http://192.168.3.12:9100"
GNMIC_METRICS_URL="http://gnmic:9804/metrics"

PROM_PATH="/var/lib/containers/storage/volumes/prometheus-data/_data"


#
# Output helpers
#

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


#
# Service validation
#

check_service() {
    local service="$1"

    if systemctl is-active --quiet "$service"; then
        pass "systemd service: $service"
    else
        fail "systemd service: $service"
    fi
}


#
# HTTP endpoint validation
#

check_url() {
    local description="$1"
    local url="$2"

    if curl -fsS --max-time 5 "$url" >/dev/null 2>&1; then
        pass "$description"
    else
        fail "$description"
    fi
}


#
# Prometheus query validation
#
# Success requires Prometheus to return at least one result.
#

check_prom_query() {
    local description="$1"
    local query="$2"
    local result

    result="$(
        curl -fsSG \
            --max-time 5 \
            --data-urlencode "query=$query" \
            "${PROMETHEUS_URL}/api/v1/query" \
            2>/dev/null
    )"

    if [[ -z "$result" ]]; then
        fail "$description"
        return
    fi

    if echo "$result" |
        python3 -c '
import json
import sys

try:
    data = json.load(sys.stdin)

    if data.get("status") != "success":
        sys.exit(1)

    result = data.get("data", {}).get("result", [])

    sys.exit(0 if result else 1)

except Exception:
    sys.exit(1)
'
    then
        pass "$description"
    else
        fail "$description"
    fi
}


#
# Header
#

echo
echo "========================================"
echo " NOC Stack Validation"
echo " $(date)"
echo " Host: $(hostname)"
echo "========================================"
echo


#
# 1. Systemd / Quadlet services
#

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


#
# 2. Podman containers
#

echo
echo "--- Podman containers ---"

for container in \
    grafana \
    prometheus \
    node-exporter \
    gnmic
do

    if sudo podman container exists "$container"; then

        state="$(
            sudo podman inspect \
                --format '{{.State.Status}}' \
                "$container" \
                2>/dev/null
        )"

        if [[ "$state" == "running" ]]; then
            pass "container: $container"
        else
            fail "container: $container ($state)"
        fi

    else
        fail "container: $container (not found)"
    fi

done


#
# 3. Podman NOC network
#

echo
echo "--- NOC network ---"

if sudo podman network exists noc; then
    pass "Podman network: noc"
else
    fail "Podman network: noc"
fi


#
# 4. Application endpoints
#

echo
echo "--- Application endpoints ---"

check_url \
    "Grafana API health" \
    "${GRAFANA_URL}/api/health"

check_url \
    "Prometheus ready" \
    "${PROMETHEUS_URL}/-/ready"

check_url \
    "Prometheus healthy" \
    "${PROMETHEUS_URL}/-/healthy"

check_url \
    "Node Exporter metrics" \
    "${NODE_EXPORTER_URL}/metrics"


#
# 5. Prometheus scrape targets
#

echo
echo "--- Prometheus targets ---"

TARGET_JSON="$(
    curl -fsS \
        --max-time 5 \
        "${PROMETHEUS_URL}/api/v1/targets" \
        2>/dev/null
)"

if [[ -n "$TARGET_JSON" ]]; then

    #
    # Display all active Prometheus targets.
    #
    echo "$TARGET_JSON" |
        python3 -c '
import json
import sys

try:
    data = json.load(sys.stdin)

    targets = data.get("data", {}).get("activeTargets", [])

    print()
    print(f"{\"JOB\":20} {\"STATE\":7} SCRAPE URL")
    print("-" * 80)

    for target in targets:
        job = target.get("labels", {}).get("job", "?")
        health = target.get("health", "?")
        url = target.get("scrapeUrl", "?")

        print(f"{job:20} {health:7} {url}")

    print()

except Exception as exc:
    print(f"Unable to parse Prometheus target data: {exc}")
'

    #
    # Validate the three expected scrape jobs individually.
    #
    for job in prometheus node-exporter gnmic; do

        if echo "$TARGET_JSON" |
            python3 -c '
import json
import sys

job = sys.argv[1]

try:
    data = json.load(sys.stdin)

    for target in data.get("data", {}).get("activeTargets", []):

        target_job = target.get("labels", {}).get("job")
        health = target.get("health")

        if target_job == job and health == "up":
            sys.exit(0)

    sys.exit(1)

except Exception:
    sys.exit(1)
' "$job"
        then
            pass "Prometheus target: $job"
        else
            fail "Prometheus target: $job"
        fi

    done

else
    fail "Unable to query Prometheus targets"
fi


#
# 6. gNMIc Prometheus metrics endpoint
#

echo
echo "--- gNMIc metrics ---"

GNMI_METRICS="$(
    sudo podman exec prometheus \
        wget -qO- "$GNMIC_METRICS_URL" \
        2>/dev/null
)"

if [[ -n "$GNMI_METRICS" ]]; then

    pass "gNMIc Prometheus endpoint"

    #
    # Confirm telemetry for the FortiGate target exists.
    #
    if grep -q 'source="fgvm36"' <<<"$GNMI_METRICS"; then
        pass "FortiGate fgvm36 telemetry"
    else
        fail "FortiGate fgvm36 telemetry"
    fi

    #
    # Validate expected subscription output.
    #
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


#
# 7. Prometheus stored FortiGate telemetry
#

echo
echo "--- Prometheus stored telemetry ---"

check_prom_query \
    "Prometheus interface telemetry" \
    'interfaces_interface_state_counters_in_octets{source="fgvm36"}'

check_prom_query \
    "Prometheus CPU telemetry" \
    'system_cpus_cpu_state_total_instant{source="fgvm36"}'

check_prom_query \
    "Prometheus memory telemetry" \
    'system_memory_state_used{source="fgvm36"}'


#
# 8. Persistent Prometheus storage
#

echo
echo "--- Persistent storage ---"

if [[ -d "$PROM_PATH" ]]; then

    usage="$(
        sudo du -sh "$PROM_PATH" \
            2>/dev/null |
        awk '{print $1}'
    )"

    if [[ -n "$usage" ]]; then
        pass "Prometheus TSDB present ($usage)"
    else
        pass "Prometheus TSDB present"
    fi

else
    fail "Prometheus TSDB volume"
fi


#
# 9. Display running container summary
#

echo
echo "--- Running container summary ---"

sudo podman ps \
    --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}\t{{.Networks}}" \
    2>/dev/null

echo


#
# 10. Overall result
#

echo "========================================"
echo " Summary"
echo "========================================"
printf "PASS: %d\n" "$PASS"
printf "WARN: %d\n" "$WARN"
printf "FAIL: %d\n" "$FAIL"
echo


#
# Exit status suitable for future automation.
#

if (( FAIL > 0 )); then

    echo "RESULT: NOC validation FAILED"
    exit 2

elif (( WARN > 0 )); then

    echo "RESULT: NOC validation completed with WARNINGS"
    exit 1

else

    echo "RESULT: NOC stack is HEALTHY"
    exit 0

fi
```

