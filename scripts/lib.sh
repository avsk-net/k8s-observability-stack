#!/usr/bin/env bash
# Shared settings. Everything uses a project-local kubeconfig, so ~/.kube/config and any other cluster on the machine
# are never touched.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "${ROOT}/versions.env"
export CLUSTER=obs
export KUBECONFIG="${ROOT}/.lab/kubeconfig"
PY="${PYTHON:-python3}"
log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }
obsq()          { "${PY}" "${ROOT}/scripts/obsq.py" "$@"; }
prom_query()    { obsq prom "$1"; }
alerts_firing() { obsq alerts; }
# firing <name/severity>: that alert is active in Alertmanager right now
firing()        { alerts_firing | grep -qx "$1"; }
not_firing()    { ! firing "$1"; }
# sink_got <receiver> <alert> <status>: the alert sink received that notification
sink_got()      { obsq sink "$@"; }
sink_reset() {
  kubectl -n monitoring exec deploy/alert-sink -- python -c \
    "import urllib.request;urllib.request.urlopen(urllib.request.Request('http://localhost:8080/received',method='DELETE'))" >/dev/null
}
# loadgen <json>: change the traffic the load generator sends (rps, fail, delay_ms, tenants)
loadgen() {
  kubectl -n demo exec deploy/loadgen -- python -c \
    "import urllib.request,sys;urllib.request.urlopen(urllib.request.Request('http://localhost:9000/config',data=sys.argv[1].encode(),method='POST')).read()" "$1"
}
# num_gt <value> <threshold>: floating-point comparison for shell
num_gt() { "${PY}" -c 'import sys; sys.exit(0 if sys.argv[1] and float(sys.argv[1]) > float(sys.argv[2]) else 1)' "$1" "$2"; }
# wait_until <timeout-seconds> <description> <command...>
wait_until() {
  local limit="$1" what="$2"; shift 2
  local end=$((SECONDS + limit))
  until "$@" >/dev/null 2>&1; do
    ((SECONDS < end)) || die "timed out after ${limit}s waiting for: ${what}"
    sleep 5
  done
  log "ok: ${what}"
}
