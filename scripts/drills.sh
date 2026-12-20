#!/usr/bin/env bash
# The three failure scenarios the observability stack itself must survive. Each drill states what it expects, asserts it, and
# puts everything back. Usage: drills.sh cardinality|storage|misrouting
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
healthy='{"rps":20,"fail":0,"delay_ms":0,"tenants":0}'
up_is()      { [[ "$(prom_query 'sum(up{job="obsdemo"})')" == "$1" ]]; }
head_series() { prom_query 'prometheus_tsdb_head_series'; }
rate_ok()    { num_gt "$(prom_query 'sum(rate(http_requests_total{service="obsdemo"}[1m]))')" 5; }

# A drill that starts while an earlier incident is still active proves nothing: Alertmanager will not re-notify an alert it
# already sent inside repeat_interval. So demand a clean slate first.
clean_slate() {
  log "precondition: none of the alerts this drill looks for is already active, and both targets are up"
  loadgen "${healthy}"
  local a
  for a in "$@"; do wait_until 1800 "${a} is not active" not_firing "${a}"; done
  wait_until 300 "both obsdemo targets are up" up_is 2
}

cardinality() {
  log "DRILL cardinality explosion: a metric label that takes a new value on almost every request"
  clean_slate "ObsdemoScrapeSampleLimitExceeded/page" "PrometheusSeriesGrowthHigh/ticket" "ObsdemoDown/page"
  sink_reset
  local before; before=$(head_series); log "head series before: ${before}"

  log "stage 1: 1200 distinct tenant ids. A counter exposes TWO samples per label set (_total and _created), so that is about 2400 samples per pod: under the 5000 sampleLimit, Prometheus absorbs it, and a ticket warns"
  loadgen '{"rps":200,"fail":0,"delay_ms":0,"tenants":1200}'
  wait_until 900 "PrometheusSeriesGrowthHigh/ticket active" firing "PrometheusSeriesGrowthHigh/ticket"
  wait_until 120 "the ticket reached the ticket receiver" sink_got ticket PrometheusSeriesGrowthHigh firing
  local mid; mid=$(head_series); log "head series now: ${mid}"
  num_gt "$("${PY}" -c 'import sys;print(float(sys.argv[2])-float(sys.argv[1]))' "${before}" "${mid}")" 1500 \
    || die "head series did not grow by more than 1500 (before ${before}, now ${mid})"
  up_is 2 || die "targets should still be up in stage 1"

  log "stage 2: 50000 distinct ids: each pod passes sampleLimit, the scrape is REJECTED whole, the service goes blind"
  loadgen '{"rps":200,"fail":0,"delay_ms":0,"tenants":50000}'
  wait_until 900 "ObsdemoScrapeSampleLimitExceeded/page active" firing "ObsdemoScrapeSampleLimitExceeded/page"
  wait_until 120 "the page reached the page receiver" sink_got page ObsdemoScrapeSampleLimitExceeded firing
  up_is 0 || die "expected both obsdemo targets to be rejected (up=0)"
  log "confirmed: the pods are healthy but Prometheus sees up=0, so RED metrics and SLO alerts are blind"

  log "mitigation: drop the offending metric at scrape time (no redeploy; both the _total and the _created series), then restart the pods to clear their memory"
  kubectl -n demo patch servicemonitor obsdemo --type merge -p \
    '{"spec":{"endpoints":[{"port":"http","path":"/metrics","interval":"15s","metricRelabelings":[{"sourceLabels":["__name__"],"regex":"obsdemo_tenant_requests_(total|created)","action":"drop"}]}]}}'
  loadgen "${healthy}"
  wait_until 300 "both targets scrape again (up=2)" up_is 2
  wait_until 300 "RED metrics are flowing again" rate_ok
  wait_until 900 "ObsdemoScrapeSampleLimitExceeded no longer active" not_firing "ObsdemoScrapeSampleLimitExceeded/page"
  kubectl apply -k "${ROOT}/deploy/manifests" >/dev/null     # restore the committed ServiceMonitor
  kubectl -n demo rollout restart deploy/obsdemo >/dev/null
  kubectl -n demo rollout status deploy/obsdemo --timeout=180s >/dev/null
  log "PASS cardinality: detected at two stages, blind spot observed, fixed without a redeploy"
  log "note: the extra series stay in Prometheus's head until it garbage-collects them (up to about 2 h); that costs memory only"
}

storage() {
  log "DRILL Prometheus storage near its limit"
  local used; used=$(prom_query 'prometheus_tsdb_storage_blocks_bytes + prometheus_tsdb_wal_storage_size_bytes + prometheus_tsdb_head_chunks_storage_size_bytes')
  log "current usage (blocks + WAL + head chunks): ${used} bytes"
  local limit_mb; limit_mb=$("${PY}" -c 'import sys,math;print(max(1, math.floor(float(sys.argv[1])/1e6*0.8)))' "${used}")
  log "lowering retentionSize to ${limit_mb}MB (Prometheus reads MB as MiB), below what is already used: the ratio must exceed the 85% alert threshold"
  kubectl -n monitoring patch prometheus kps-prometheus --type merge -p "{\"spec\":{\"retentionSize\":\"${limit_mb}MB\"}}"
  wait_until 600 "Prometheus restarted with the new limit" bash -c "source '${ROOT}/scripts/lib.sh'; [[ \"\$(prom_query 'prometheus_tsdb_retention_limit_bytes')\" == \"$((limit_mb * 1024 * 1024))\" ]]"
  wait_until 600 "PrometheusStorageNearRetentionLimit/ticket active" firing "PrometheusStorageNearRetentionLimit/ticket"
  log "blocks=$(prom_query 'prometheus_tsdb_storage_blocks_bytes') wal=$(prom_query 'prometheus_tsdb_wal_storage_size_bytes') head_chunks=$(prom_query 'prometheus_tsdb_head_chunks_storage_size_bytes') limit=$(prom_query 'prometheus_tsdb_retention_limit_bytes')"
  log "the WAL and head cannot be trimmed by retention: only whole old blocks are deleted (see the runbook)"
  kubectl -n monitoring patch prometheus kps-prometheus --type merge -p '{"spec":{"retentionSize":"1GB"}}'
  wait_until 600 "limit restored to 1GB" bash -c "source '${ROOT}/scripts/lib.sh'; [[ \"\$(prom_query 'prometheus_tsdb_retention_limit_bytes')\" == '1073741824' ]]"
  wait_until 600 "the alert resolved" not_firing "PrometheusStorageNearRetentionLimit/ticket"
  log "PASS storage"
}

drill_rule() {  # apply a PrometheusRule with two alerts that Alertmanager cannot route
  kubectl apply -f - <<'YAML' >/dev/null
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata: {name: drill-misroute, namespace: monitoring}
spec:
  groups:
    - name: drill
      rules:
        - {alert: DrillNoSeverity, expr: vector(1), labels: {team: drill}}
        - {alert: DrillTypoSeverity, expr: vector(1), labels: {team: drill, severity: pagee}}
YAML
}

misrouting() {
  log "DRILL Alertmanager misrouting"
  sink_reset
  log "part 1: two alerts nobody can route (no severity, and a typo). They must NOT reach page or ticket by accident"
  drill_rule
  wait_until 300 "DrillNoSeverity lands in 'unrouted'" sink_got unrouted DrillNoSeverity firing
  wait_until 300 "DrillTypoSeverity lands in 'unrouted'" sink_got unrouted DrillTypoSeverity firing
  ! sink_got page DrillNoSeverity firing || die "an unroutable alert paged someone"
  ! sink_got ticket DrillNoSeverity firing || die "an unroutable alert opened a ticket"
  wait_until 600 "AlertWithoutRoutingLabel reports the problem to the ticket receiver" sink_got ticket AlertWithoutRoutingLabel firing
  kubectl delete prometheusrule drill-misroute -n monitoring >/dev/null
  wait_until 300 "AlertWithoutRoutingLabel clears" not_firing "AlertWithoutRoutingLabel/ticket"

  log "part 2: the receiver is down. Alertmanager is healthy, notifications fail"
  sink_reset
  kubectl -n monitoring scale deploy/alert-sink --replicas=0 >/dev/null
  kubectl -n monitoring wait --for=delete pod -l app=alert-sink --timeout=120s >/dev/null
  # A fresh alert name on purpose: re-creating one that was already notified is suppressed by Alertmanager's notification log.
  kubectl apply -f - <<'YAML' >/dev/null
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata: {name: drill-outage, namespace: monitoring}
spec:
  groups:
    - name: drill
      rules:
        - {alert: DrillOutage, expr: vector(1), labels: {team: drill}}
YAML
  wait_until 900 "AlertmanagerNotificationsFailing fires (seen by Prometheus, not deliverable)" \
    bash -c "source '${ROOT}/scripts/lib.sh'; [[ -n \"\$(prom_query 'ALERTS{alertname=\"AlertmanagerNotificationsFailing\",alertstate=\"firing\"}')\" ]]"
  log "this is the limit of in-band alerting: the alert about failed delivery uses the same failing path"
  kubectl -n monitoring scale deploy/alert-sink --replicas=1 >/dev/null
  kubectl -n monitoring rollout status deploy/alert-sink --timeout=180s >/dev/null
  wait_until 900 "Alertmanager retried and the backlog arrived (late, but it arrived)" sink_got unrouted DrillOutage firing
  wait_until 300 "the alert about the failed delivery itself arrived too" sink_got ticket AlertmanagerNotificationsFailing firing
  kubectl delete prometheusrule drill-outage -n monitoring >/dev/null
  wait_until 600 "AlertmanagerNotificationsFailing clears" not_firing "AlertmanagerNotificationsFailing/ticket"
  log "PASS misrouting"
}

case "${1:-}" in
  cardinality) cardinality ;; storage) storage ;; misrouting) misrouting ;;
  *) echo "usage: $0 cardinality|storage|misrouting" >&2; exit 2 ;;
esac
