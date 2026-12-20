#!/usr/bin/env bash
# End-to-end proof that the pipeline works: metrics, rules, logs, traces, the log-to-trace link, dashboards, the alert path.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

targets_up()   { [[ "$(prom_query 'sum(up{job="obsdemo"})')" == "2" ]]; }
rate_ok()      { num_gt "$(prom_query 'sum(rate(http_requests_total{service="obsdemo"}[1m]))')" 5; }
watchdog_ok()  { sink_got watchdog Watchdog firing; }
logs_ok()      { obsq loki-trace-id; }
slo_data()     { [[ -n "$(prom_query 'slo:sli_error:ratio_rate5m{sloth_slo="availability"}')" ]]; }
gf() { obsq grafana "$1"; }

log "1. every pod is ready"
kubectl wait --for=condition=Ready pods --all -n monitoring --timeout=300s >/dev/null
kubectl wait --for=condition=Ready pods --all -n demo --timeout=300s >/dev/null

log "2. traffic flows and Prometheus scrapes both obsdemo pods"
loadgen '{"rps":20,"fail":0,"delay_ms":0,"tenants":0}'
wait_until 240 "2 obsdemo targets up" targets_up
wait_until 240 "request rate above 5/s" rate_ok

log "3. our rules are loaded, and every alert of ours links to a runbook"
"${PY}" "${ROOT}/scripts/check-runbooks.py"
loaded=$(kubectl get --raw "/api/v1/namespaces/monitoring/services/kps-prometheus:9090/proxy/api/v1/rules" \
  | "${PY}" -c 'import sys,json; print(" ".join(sorted({r["name"] for g in json.load(sys.stdin)["data"]["groups"] for r in g["rules"] if r["type"]=="alerting"})))')
for a in ObsdemoAvailabilityBudgetBurn ObsdemoLatencyBudgetBurn ObsdemoDown PrometheusSeriesGrowthHigh AlertWithoutRoutingLabel; do
  grep -qw "${a}" <<<"${loaded}" || die "alert ${a} is not loaded in Prometheus"
done

log "4. the dead man's switch (Watchdog) reaches its receiver"
wait_until 300 "Watchdog delivered to the sink" watchdog_ok

log "5. logs reach Loki as JSON with a trace_id"
wait_until 300 "obsdemo log lines with a trace_id in Loki" logs_ok
trace_id=$(obsq loki-trace-id)
log "   trace_id taken from a log line: ${trace_id}"

log "6. THE LINK: that same trace exists in Tempo, with obsdemo spans"
wait_until 180 "trace ${trace_id} found in Tempo" obsq tempo-has "${trace_id}"

log "7. Grafana has both datasources and our dashboards, and every dashboard query returns data"
ds=$(gf /api/datasources)
grep -q '"uid":"loki"' <<<"${ds}" || die "Loki datasource missing"
grep -q '"uid":"tempo"' <<<"${ds}" || die "Tempo datasource missing"
titles=$(gf '/api/search?type=dash-db')
for t in "RED: service" "SLO: error budgets" "USE Method / Node"; do
  grep -q "${t}" <<<"${titles}" || die "dashboard '${t}' not found in Grafana"
done
wait_until 600 "SLO recording rules have data" slo_data
"${PY}" "${ROOT}/scripts/check-dashboards.py"

log "8. quiet system: nothing pages while traffic is healthy"
if alerts_firing | grep -E '/page$'; then die "a page is firing on a healthy system"; fi
log "ALL CHECKS PASSED"
