#!/usr/bin/env bash
# Create the kind cluster and install the whole stack. Idempotent: safe to re-run.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
mkdir -p "${ROOT}/.lab"

free_gb=$(df --output=avail -BG / | tail -1 | tr -dc '0-9')
((free_gb >= 6)) || die "only ${free_gb} GB free on /; the stack needs about 5 GB of images. Free space or run \`make down\` on other labs."

if kind get clusters 2>/dev/null | grep -qx "${CLUSTER}"; then
  log "cluster ${CLUSTER} exists"; kind export kubeconfig --name "${CLUSTER}" --kubeconfig "${KUBECONFIG}" >/dev/null
else
  log "creating kind cluster ${CLUSTER} (1 node)"
  kind create cluster --name "${CLUSTER}" --image "${KIND_NODE_IMAGE}" --config "${ROOT}/kind/kind-config.yaml" --kubeconfig "${KUBECONFIG}"
fi

log "building and loading the demo image"
docker build -q -t obsdemo:local "${ROOT}/app" >/dev/null
kind load docker-image obsdemo:local --name "${CLUSTER}"

kubectl apply -f "${ROOT}/deploy/manifests/namespaces.yaml"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null 2>&1 || true
helm repo add grafana https://grafana.github.io/helm-charts >/dev/null 2>&1 || true
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts >/dev/null 2>&1 || true
helm repo update >/dev/null

# The Grafana admin password is random, kept only in the git-ignored .lab/ directory.
[[ -s "${ROOT}/.lab/grafana-password" ]] || (umask 077; openssl rand -base64 18 | tr -d '=/+' > "${ROOT}/.lab/grafana-password")

log "kube-prometheus-stack ${KUBE_PROMETHEUS_STACK_VERSION}"
helm upgrade --install kps prometheus-community/kube-prometheus-stack --version "${KUBE_PROMETHEUS_STACK_VERSION}" \
  -n monitoring -f "${ROOT}/deploy/values/kube-prometheus-stack.yaml" \
  --set-string "grafana.adminPassword=$(cat "${ROOT}/.lab/grafana-password")" --wait --timeout 20m
log "Loki ${LOKI_VERSION}"
helm upgrade --install loki grafana/loki --version "${LOKI_VERSION}" -n monitoring -f "${ROOT}/deploy/values/loki.yaml" --wait --timeout 15m
log "OpenTelemetry Collector ${OTEL_COLLECTOR_VERSION}"
helm upgrade --install otel open-telemetry/opentelemetry-collector --version "${OTEL_COLLECTOR_VERSION}" -n monitoring \
  -f "${ROOT}/deploy/values/otel-collector.yaml" --wait --timeout 15m

log "demo workload, alert sink, rules, dashboards"
kubectl apply -k "${ROOT}/deploy/manifests"
kubectl -n monitoring rollout status deploy/tempo --timeout=300s
kubectl -n demo rollout status deploy/obsdemo deploy/loadgen --timeout=300s
kubectl -n monitoring rollout status deploy/alert-sink --timeout=300s
log "up. Grafana: make grafana (user admin, password in .lab/grafana-password). Next: make verify"
