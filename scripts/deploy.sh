#!/usr/bin/env bash
# Rebuild the demo image and re-apply rules, dashboards and workloads (after editing app/ or deploy/).
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
docker build -q -t obsdemo:local "${ROOT}/app" >/dev/null
kind load docker-image obsdemo:local --name "${CLUSTER}"
kubectl apply -k "${ROOT}/deploy/manifests"
kubectl -n demo rollout restart deploy/obsdemo deploy/loadgen
kubectl -n monitoring rollout restart deploy/alert-sink
kubectl -n demo rollout status deploy/obsdemo deploy/loadgen --timeout=300s
