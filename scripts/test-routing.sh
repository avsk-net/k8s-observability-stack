#!/usr/bin/env bash
# Prove Alertmanager routes each kind of alert to the right receiver, using amtool on the config that is deployed.
# A misrouted alert is the quietest failure there is: nothing errors, nobody is told.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck disable=SC1091
source versions.env
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp}"' EXIT
"${PYTHON:-python3}" - "${tmp}/alertmanager.yml" <<'PY'
import sys, yaml
values = yaml.safe_load(open("deploy/values/kube-prometheus-stack.yaml"))
yaml.safe_dump(values["alertmanager"]["config"], open(sys.argv[1], "w"))
PY
amtool() { docker run --rm --entrypoint amtool -v "${tmp}:/c:ro" "${AMTOOL_IMAGE}" "$@"; }
chmod 755 "${tmp}"; chmod 644 "${tmp}/alertmanager.yml"
amtool check-config /c/alertmanager.yml >/dev/null
fail=0
expect() {  # receiver, labels...
  local want="$1"; shift
  if amtool config routes test --config.file=/c/alertmanager.yml --verify.receivers="${want}" "$@" >/dev/null 2>&1; then
    printf '  PASS  %-9s <- %s\n' "${want}" "$*"
  else
    printf '  FAIL  expected %s for %s, got: ' "${want}" "$*"; amtool config routes test --config.file=/c/alertmanager.yml "$@" || true; fail=1
  fi
}
expect page      alertname=ObsdemoAvailabilityBudgetBurn severity=page
expect page      alertname=KubePodCrashLooping severity=critical
expect ticket    alertname=PrometheusSeriesGrowthHigh severity=ticket
expect ticket    alertname=KubeMemoryOvercommit severity=warning
expect watchdog  alertname=Watchdog severity=none
expect "null"    alertname=InfoInhibitor severity=none
expect "null"    alertname=Something severity=info
# The misrouting cases: these must NOT reach page or ticket. They land in "unrouted" where a test can see them.
expect unrouted  alertname=NoSeverityAtAll
expect unrouted  alertname=TypoInSeverity severity=pagee
exit "${fail}"
