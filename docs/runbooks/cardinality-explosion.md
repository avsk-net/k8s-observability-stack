# Cardinality explosion (`PrometheusSeriesGrowthHigh`, `ObsdemoScrapeSampleLimitExceeded`)

## What this means
A metric gained a label with an unbounded set of values (user id, request id, URL, tenant). Every distinct value is a new time series,
and each series costs memory in Prometheus's head for hours. Two alerts cover two stages:
- `PrometheusSeriesGrowthHigh` (ticket): head series grew by more than 1500 in 5 minutes. Prometheus is absorbing it, at a price.
- `ObsdemoScrapeSampleLimitExceeded` (page): the target exceeded its `sampleLimit` (5000) and **the whole scrape was rejected**.
  Prometheus is safe, but that service's RED metrics, and the SLOs built on them, are blind. `ObsdemoDown` fires too.

## Check
1. Which metric? In Prometheus: `topk(10, count by (__name__) ({__name__=~".+"}))` (heavy; run it once). In the lab it is
   `obsdemo_tenant_requests_total`.
2. Which label? `count(count by (tenant_id) (obsdemo_tenant_requests_total))`.
3. Who started it? A recent deploy that added the label, or a client sending unique values.

## Fix
1. Stop the bleeding without redeploying: drop the metric or the label at scrape time, with a `metricRelabelings` rule on the
   ServiceMonitor (the drill does exactly this: `make drill-cardinality`).
2. Fix the code: put the identifier in a log field or a trace attribute, not a metric label. Only bounded sets (route template, status
   class, region) belong in labels.
3. Keep a limit as a safety net, and decide on purpose what it should do: `sampleLimit` protects Prometheus but blinds the target;
   a relabel rule or `labelLimit` protects more gently.

## Verify
`up{job="obsdemo"}` is 1 again, `prometheus_target_scrapes_exceeded_sample_limit_total` stops increasing, and both alerts resolve.
Old series linger in the head until Prometheus garbage-collects it (up to a couple of hours); that is normal and costs memory only.
