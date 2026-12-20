SHELL := /bin/bash
VENV  ?= $(CURDIR)/.venv
export PYTHON := $(VENV)/bin/python
include versions.env
PROMTOOL := docker run --rm --entrypoint promtool -v $(CURDIR):/w:ro -w /w $(PROMTOOL_IMAGE)
SLOTH    := docker run --rm --user $(shell id -u):$(shell id -g) -v $(CURDIR)/deploy/rules:/rules $(SLOTH_IMAGE)
KUBECONFORM := docker run --rm -v $(CURDIR):/w -w /w ghcr.io/yannh/kubeconform:v0.7.0 -strict -summary -ignore-missing-schemas \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

.DEFAULT_GOAL := help
help:        ## list targets
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-18s %s\n", $$1, $$2}'

venv:        ## virtualenv with the app's and the tools' Python dependencies (Python 3.12)
	python3 -m venv $(VENV) && $(VENV)/bin/pip install -q -r app/requirements-dev.txt

# ---- no cluster needed -------------------------------------------------------------------------------------------
test:        ## unit tests for the demo app
	cd app && $(PYTHON) -m pytest -q
rules:       ## regenerate burn-rate rules (Sloth), the PrometheusRule and the dashboards from their sources
	$(SLOTH) generate -i /rules/slo/obsdemo.yml -o /rules/generated/slo-rules.yml
	$(PYTHON) scripts/build-rules.py
	$(PYTHON) scripts/gen-dashboards.py
rules-check: ## fail if generated files are stale, rule syntax is wrong, or a runbook is missing
	$(SLOTH) generate -i /rules/slo/obsdemo.yml -o /rules/generated/slo-rules.yml && git diff --exit-code deploy/rules/generated
	$(PYTHON) scripts/build-rules.py --check
	$(PYTHON) scripts/gen-dashboards.py --check
	$(PROMTOOL) check rules deploy/rules/generated/slo-rules.yml deploy/rules/alerts.yml
	$(PYTHON) scripts/check-runbooks.py
test-rules:  ## promtool unit tests for every alert (positive case, silent control, labels, runbook)
	$(PROMTOOL) test rules rules-tests/slo.test.yml rules-tests/alerts.test.yml
routing-test: ## amtool: every kind of alert reaches the right receiver, unroutable ones land in "unrouted"
	./scripts/test-routing.sh
helm-repos:  ## add the Helm repositories (idempotent; a clean machine such as CI has none)
	@helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null 2>&1 || true
	@helm repo add grafana https://grafana.github.io/helm-charts >/dev/null 2>&1 || true
	@helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts >/dev/null 2>&1 || true
	@helm repo update >/dev/null
lint: helm-repos ## yamllint, shellcheck, helm template + kubeconform
	$(VENV)/bin/yamllint -c .yamllint .
	shellcheck -x -P SCRIPTDIR -S style scripts/*.sh
	@for c in "kps prometheus-community/kube-prometheus-stack $(KUBE_PROMETHEUS_STACK_VERSION) kube-prometheus-stack" \
	          "loki grafana/loki $(LOKI_VERSION) loki" \
	          "otel open-telemetry/opentelemetry-collector $(OTEL_COLLECTOR_VERSION) otel-collector"; do \
	  set -- $$c; helm template $$1 $$2 --version $$3 -n monitoring -f deploy/values/$$4.yaml > /dev/null || exit 1; done
	kubectl kustomize deploy/manifests > .render-manifests.yaml
	$(KUBECONFORM) .render-manifests.yaml
	@rm -f .render-manifests.yaml
check:       ## everything that needs no cluster
	$(MAKE) test rules-check test-rules routing-test lint

# ---- needs the kind cluster (about 5 GB of images) ----------------------------------------------------------------
up:          ## create the kind cluster and install the stack (10-20 minutes)
	./scripts/up.sh
deploy:      ## rebuild the demo image and re-apply rules, dashboards and workloads
	./scripts/deploy.sh
verify:      ## end to end: metrics, logs, traces, the log-to-trace link, dashboards, Watchdog
	./scripts/verify.sh
trigger-errors:  ## cause an availability burn; the page must arrive with a runbook link, then resolve
	./scripts/trigger.sh errors
trigger-latency: ## cause a latency burn; same assertions
	./scripts/trigger.sh latency
trigger-down:    ## kill the service; ObsdemoDown must page
	./scripts/trigger.sh down
trigger-reset:   ## back to healthy traffic and 2 replicas
	./scripts/trigger.sh reset
drill-cardinality: ## failure scenario: unbounded metric label
	./scripts/drills.sh cardinality
drill-storage:   ## failure scenario: Prometheus storage near its limit
	./scripts/drills.sh storage
drill-misrouting: ## failure scenario: unroutable alerts and a dead receiver
	./scripts/drills.sh misrouting
grafana:     ## open Grafana on http://localhost:3000 (change with GRAFANA_PORT=13000; user admin, password in .lab/grafana-password)
	KUBECONFIG=$(CURDIR)/.lab/kubeconfig kubectl -n monitoring port-forward svc/kps-grafana $(or $(GRAFANA_PORT),3000):80
prometheus:  ## open Prometheus on http://localhost:9090 (change with PROM_PORT=19090)
	KUBECONFIG=$(CURDIR)/.lab/kubeconfig kubectl -n monitoring port-forward svc/kps-prometheus $(or $(PROM_PORT),9090):9090
alertmanager: ## open Alertmanager on http://localhost:9093 (change with AM_PORT=19093)
	KUBECONFIG=$(CURDIR)/.lab/kubeconfig kubectl -n monitoring port-forward svc/kps-alertmanager $(or $(AM_PORT),9093):9093
down:        ## delete the cluster (the project-local kubeconfig goes with it)
	-KUBECONFIG=$(CURDIR)/.lab/kubeconfig kind delete cluster --name obs
	rm -rf .lab


.PHONY: helm-repos help venv test rules rules-check test-rules routing-test lint check up deploy verify trigger-errors trigger-latency trigger-down trigger-reset drill-cardinality drill-storage drill-misrouting grafana prometheus alertmanager down
