# k8s-observability-stack

[![ci](https://github.com/avsk-net/k8s-observability-stack/actions/workflows/ci.yml/badge.svg)](https://github.com/avsk-net/k8s-observability-stack/actions/workflows/ci.yml)

Metrics, logs and traces for a Kubernetes service, with **SLO burn-rate alerting that is tested**: kube-prometheus-stack (Prometheus,
Alertmanager, Grafana), Loki, Tempo and an OpenTelemetry Collector on a one-node kind cluster. A small demo service emits all three signals and can be
made to fail on purpose.

```
 demo service (2 pods)  --metrics (RED)-->  Prometheus --rules (Sloth burn rates)--> Alertmanager --webhooks--> alert-sink (stands in for Telegram/Slack)
        |  \--JSON logs with trace_id-->  OTel Collector (DaemonSet) --> Loki  --+
        |   \--OTLP traces------------->  OTel Collector --> Tempo  ------------+--> Grafana (RED, SLO, USE dashboards; log <-> trace links)
   load generator: sets rps, error rate, added latency, tenant-id cardinality
```

## What it proves, and how you can check it

| Requirement | How it is met | How to see it |
|---|---|---|
| RED dashboard per service | Generated Grafana dashboard (rate, errors, duration, logs), variable `service` | `make grafana` > **RED: service** |
| USE dashboard per node | kube-prometheus-stack's node-exporter USE dashboards | **Node Exporter / USE Method / Node** (one node, see ADR 0003) |
| 2 SLOs with burn-rate alerts | availability 99.5% and latency 95% < 300 ms, Sloth generates the multi-window rules | `deploy/rules/slo/obsdemo.yml`, [ADR 0001](docs/adr/0001-slo-burn-rate-alerting.md), [slo.md](docs/slo.md) |
| Logs-to-traces linking | JSON logs carry `trace_id`; Grafana turns it into a link to Tempo; Tempo links back to the logs | `make verify` step 6 takes a trace id **from a Loki log line** and finds that trace in Tempo |
| Every alert has a runbook link | `scripts/check-runbooks.py` fails CI if an alert lacks one or the file does not exist | `make rules-check`; the link arrives inside the notification |
| `promtool test rules` | 13 cases: positive, silent controls, labels and runbook annotation | `make test-rules` |
| Synthetic failure triggers each alert | `make trigger-errors / -latency / -down` cause a real failure and assert delivery with a runbook link | see Measured |
| Alertmanager misrouting | amtool tests the routing; unroutable alerts land in `unrouted`, never on a pager | `make routing-test`, `make drill-misrouting` |
| Cardinality explosion, storage full | two drills with assertions at each stage | `make drill-cardinality`, `make drill-storage` |

## Quick start
```bash
make venv && make check      # no cluster: unit tests, promtool, amtool, lint (about 2 minutes)
make up                      # kind + the whole stack (10 to 20 minutes, about 5 GB of images)
make verify                  # end to end proof
```
Step-by-step guide: [docs/local-review.md](docs/local-review.md).

## Measured on this laptop
These are real runs on a one-node kind cluster, in a lab that had been up for less than two hours (so burn-rate windows had little history).

| Scenario | Result |
|---|---|
| GitHub Actions | `check` (no cluster) **51 s**; `cluster` (kind, `make up`, `make verify`, an availability burn that must page with a runbook link) **288 s**, both green |
| `make verify` | all 8 steps pass; 16 dashboard queries return data; nothing pages while traffic is healthy |
| Total outage (100% 5xx) | `ObsdemoAvailabilityBudgetBurn` **paged within about 40 s**, delivered to the `page` receiver **with a runbook link**; with a 30-day history this would take about 7 minutes (ADR 0001) |
| Recovery | the 5 min ratio was 0 within minutes, but the page **stayed active about 26 minutes** (the 6x rule needs its 30 min window to clear), then a `resolved` notification arrived |
| Every request +450 ms | `ObsdemoLatencyBudgetBurn` paged and was delivered with a runbook link (the whole check took 713 s) |
| Service scaled to 0 | `ObsdemoDown` paged, was delivered, and resolved after the scale-up (136 s for the whole check) |
| Cardinality explosion (`make drill-cardinality`) | stage 1, 1200 tenant ids: head series grew by about 4,700 and `PrometheusSeriesGrowthHigh` ticketed; stage 2, 50,000 ids: each pod passed `sampleLimit`, the **whole scrape was rejected** (`up=0`, pods healthy, RED metrics blind), `ObsdemoScrapeSampleLimitExceeded` paged; mitigation by a `metricRelabelings` drop on the ServiceMonitor, **no redeploy**, targets back and alerts cleared |
| Prometheus storage near its limit (`make drill-storage`, 236 s) | limit lowered to 86 MiB against 108 MB used: `PrometheusStorageNearRetentionLimit` ticketed; at that moment **blocks = 0, WAL = 94 MB, head chunks = 17 MB**, so retention had nothing it was allowed to delete: the WAL and head are the part you cannot trim |
| Alertmanager misrouting (`make drill-misrouting`, 747 s) | an alert with no severity and one with a typo landed in `unrouted`, never on `page` or `ticket`, and `AlertWithoutRoutingLabel` reported them; with the receiver down `AlertmanagerNotificationsFailing` fired in Prometheus but nobody could be told; once the receiver returned, **Alertmanager delivered the whole backlog**, including the alert about the failure, late |

## What the build found (bugs in my own work)
- **An SLI that is empty when healthy.** `sum(rate(5xx...))` returns *nothing* when there are no 5xx series, so the error ratio and the budget panels were blank
  exactly when everything was fine. promtool did not catch it because every test had some errors. Fixed with `or vector(0)`, with a test for the all-healthy case, and
  the dashboard checker caught the same bug in the RED panel.
- **A drill that was wrong, three times.** A counter exposes two samples per label set, so my first "3000 tenants" stage already breached the 5000-sample limit;
  Prometheus reads `52MB` as MiB; and re-creating an already-notified alert is silently suppressed by Alertmanager's notification log. The assertions caught all three.
- **Tempo was OOMKilled** after about three hours at 100% sampling (compaction of the accumulated blocks needed more than 512 Mi), which broke `make verify` on a long-running lab. Limit raised to 1 Gi, retention cut to 1 hour; the real answer is sampling.
- **CI found what my laptop hid**: `make lint` templated Helm charts from repositories that only existed on my machine (a clean runner has none), so the first GitHub run failed until the target added them itself.
- **A deprecated chart.** The upstream `grafana/tempo` chart is deprecated, so Tempo is a small manifest pinned by digest ([ADR 0003](docs/adr/0003-lab-limits-and-what-is-not-real.md)).
- A `ServiceMonitor` field in the wrong place passed lint (CRDs were skipped) and failed only at `make up`; kubeconform now validates the CRD schemas.
- **My timeout was wrong, not the alert.** I expected a page to clear in 15 minutes; the 30-minute window is the design. The runbook and ADR now say so.

## Honest limits
- **Lab scale**: one node, single replicas, no remote storage, no authentication in front of the backends. The "USE per node" view shows one node. See [ADR 0003](docs/adr/0003-lab-limits-and-what-is-not-real.md).
- **Telegram and Slack were not run.** Delivery goes to an in-cluster webhook sink so the lab needs no secret and can be tested; the real receiver config is in [ADR 0002](docs/adr/0002-alert-delivery.md) and is untested.
- **No real Prometheus scaling.** The interview answer (sharding, federation, remote write, Thanos/Mimir) is not built here.
- **"Storage full" is simulated by lowering the size limit** below current usage; a truly full disk (failed compaction, WAL corruption) would take down this machine, so it is documented, not run.
- **Dead man's switch is in-cluster only**: nothing external notices if Alertmanager itself dies.
- The 30-day SLO window only fills after 30 days of data; in a fresh lab the ratios use whatever history exists.

## Layout
```
app/obsdemo/     demo service, load generator, alert sink (one image, three roles), tests
deploy/values/   Helm values: kube-prometheus-stack (incl. Alertmanager routing), Loki, OTel Collector
deploy/rules/    SLO spec (Sloth), generated burn-rate rules, hand-written alerts
deploy/manifests Kustomize: demo workload, alert sink, Tempo, PrometheusRule and dashboards (generated)
rules-tests/     promtool unit tests
scripts/         up, verify, trigger, drills, routing test, runbook and dashboard checks
docs/            ADRs, SLO design, runbooks (one per alert family), local review guide
```
