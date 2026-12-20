# Check it yourself, step by step

Needs Docker, `kind`, `kubectl`, `helm`, `make`, Python 3.12 and about **6 GB free disk**. Run the first block without any cluster; it already
proves the alert logic. The second block builds the cluster (10 to 20 minutes, slow on a first image pull).

## A. No cluster (about 2 minutes)
```bash
make venv
make check          # unit tests, generated files fresh, promtool tests, amtool routing, yamllint, shellcheck, kubeconform
```
What each part proves:
| Command | Proves |
|---|---|
| `make test-rules` | each alert fires when the maths says it should, and stays silent for healthy and merely-bad input |
| `make routing-test` | page / ticket / watchdog go where they should; an alert with no severity, or a typo, lands in `unrouted` and not on a pager |
| `make rules-check` | the Sloth output and the dashboards in Git are what the sources generate, every alert links to a runbook that exists |

Look inside a test so you believe it: open `rules-tests/slo.test.yml`. The first case feeds one healthy hour and then a total outage and asserts
**no alert 1 minute in, a page 5 minutes in**. Change `66m` to `61m` in the first case and run `make test-rules`: it must fail.

## B. The cluster
```bash
make up             # kind (1 node) + Prometheus stack + Loki + Tempo + OpenTelemetry Collector + the demo app
make verify         # metrics, rules, logs, traces, the log-to-trace link, dashboards, Watchdog
make grafana        # http://localhost:3000   user: admin   password: cat .lab/grafana-password
                    # port 3000 busy? make grafana GRAFANA_PORT=13000   (likewise PROM_PORT, AM_PORT)
```
In Grafana open **RED: service** (rate, errors, duration, logs), **SLO: error budgets**, and **Node Exporter / USE Method / Node**.
In the logs panel click a `trace_id`: it opens that trace in Tempo. That link is step 6 of `make verify`.

## C. Make it fail on purpose
Each trigger causes a real failure, waits for the page, checks it reached the `page` receiver **with a runbook link**, then recovers and waits for
the `resolved` notification. They take 10 to 25 minutes because burn-rate alerts are deliberately slow to fire and slow to clear.
```bash
make trigger-errors      # 100% of requests fail    -> ObsdemoAvailabilityBudgetBurn
make trigger-latency     # every request +450 ms    -> ObsdemoLatencyBudgetBurn
make trigger-down        # scale to 0               -> ObsdemoDown
make trigger-reset
```
Watch it happen in another terminal: `make alertmanager` and open http://localhost:9093, or read what was delivered:
`kubectl -n monitoring logs deploy/alert-sink`.

## D. The three failure scenarios
```bash
make drill-cardinality   # unbounded label: growth ticket, then sampleLimit rejects the scrape and the service goes blind; fix without a deploy
make drill-storage       # retention size below current usage: ticket; the WAL and head cannot be trimmed
make drill-misrouting    # unroutable alerts land in "unrouted"; a dead receiver is visible to Prometheus but cannot be delivered
```
Read the matching runbook in `docs/runbooks/` first, then run the drill and compare what you saw to what it says.

## E. Clean up
```bash
make down           # deletes the cluster and .lab/ (the Grafana password goes with it)
```
