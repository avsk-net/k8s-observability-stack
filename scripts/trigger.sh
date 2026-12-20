#!/usr/bin/env bash
# Synthetic failure triggers. Each one causes a real failure, proves the alert fires AND is delivered to the right receiver
# with a runbook link, then recovers and proves it resolves.   Usage: trigger.sh errors|latency|down|reset
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

has_runbook() { obsq sink-count "$1" | grep -qv '^0$' && kubectl -n monitoring exec deploy/alert-sink -- python -c \
  "import urllib.request,sys,json;d=json.load(urllib.request.urlopen('http://localhost:8080/received?receiver=$1'));sys.exit(0 if all((e['runbook_url'] or '').find('docs/runbooks/')>0 for e in d) else 1)"; }

slo_case() {  # <alert> <page-or-ticket> <inject-json>
  local alert="$1"
  log "TRIGGER ${alert}: inject $3"
  sink_reset; loadgen "$3"
  wait_until 1200 "${alert}/page is active in Alertmanager" firing "${alert}/page"
  wait_until 120 "${alert} (firing) delivered to the page receiver" sink_got page "${alert}" firing
  has_runbook page || die "a page notification arrived without a runbook link"
  log "RECOVER: back to healthy traffic"
  loadgen '{"rps":20,"fail":0,"delay_ms":0,"tenants":0}'
  # A burn-rate page clears slowly ON PURPOSE: the 6x rule's short window is 30 minutes, so the injected errors keep the
  # alert active until they age out of it. WAIT_RESOLVE=0 skips this wait (CI does, to stay short).
  if [[ "${WAIT_RESOLVE:-1}" == 1 ]]; then
    wait_until 3000 "${alert}/page no longer active (about 30 min: the 30 m window must clear)" not_firing "${alert}/page"
    wait_until 180 "${alert} (resolved) delivered" sink_got page "${alert}" resolved
    log "PASS ${alert}: fired, was delivered with a runbook link, and resolved"
  else
    log "PASS ${alert}: fired and was delivered with a runbook link (resolution not waited for)"
  fi
}

case "${1:-}" in
  errors)  slo_case ObsdemoAvailabilityBudgetBurn page '{"rps":30,"fail":1.0,"delay_ms":0,"tenants":0}' ;;
  latency) slo_case ObsdemoLatencyBudgetBurn page '{"rps":30,"fail":0,"delay_ms":450,"tenants":0}' ;;
  down)
    log "TRIGGER ObsdemoDown: scale obsdemo to 0"
    sink_reset; kubectl -n demo scale deploy/obsdemo --replicas=0
    wait_until 300 "ObsdemoDown/page active" firing "ObsdemoDown/page"
    wait_until 120 "ObsdemoDown delivered to the page receiver" sink_got page ObsdemoDown firing
    kubectl -n demo scale deploy/obsdemo --replicas=2; kubectl -n demo rollout status deploy/obsdemo --timeout=180s
    wait_until 600 "ObsdemoDown resolved at the receiver" sink_got page ObsdemoDown resolved
    log "PASS ObsdemoDown" ;;
  reset)
    loadgen '{"rps":20,"fail":0,"delay_ms":0,"tenants":0}'
    kubectl -n demo scale deploy/obsdemo --replicas=2 >/dev/null; log "traffic reset" ;;
  *) echo "usage: $0 errors|latency|down|reset" >&2; exit 2 ;;
esac
