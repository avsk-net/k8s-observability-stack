# SLO design for `obsdemo`

## What a user of this service cares about
1. The request works.
2. The request is fast enough.

So two SLIs, both measured at the service from the RED metrics (`http_requests_total`, `http_request_duration_seconds`).

| SLO | SLI (good events / all events) | Objective | Error budget over 30 days |
|---|---|---|---|
| Availability | requests that do not return 5xx | 99.5% | 0.5% of requests; about 3 h 36 min if the service were fully down |
| Latency | requests that finish in under 300 ms | 95% | 5% of requests may be slower |

## Why these numbers
- **99.5%, not 99.99%.** Each extra nine costs far more than it earns, and this service has one dependency chain and two replicas. 99.5% is
  a promise the architecture can keep; a tighter one would be a promise only an on-call engineer's sleep could keep.
- **95% under 300 ms, not p99.** A percentile of the tail is dominated by a handful of requests and gives a noisy budget. "Share of requests under
  a threshold" is a ratio like the availability SLI and burns smoothly.
- **Measured at the service, not at the load balancer.** Simpler here; the cost is that failures before the request reaches the service (DNS, the
  load balancer) are invisible. A synthetic probe from outside would close that gap.
- **4xx are not errors.** A client sending bad input is the system working. The cost is that a bug that wrongly returns 4xx would not burn the budget.

## What to do when the budget is spent
Policy, not tooling: when `slo:period_error_budget_remaining:ratio` hits 0 for the period, feature work on this service pauses in favour of
reliability work until the budget recovers. The SLO dashboard shows the remaining budget and the current burn rate.

## Known weaknesses of the setup
- With no traffic the SLI is undefined and nothing fires; `ObsdemoDown` covers total absence.
- The 30-day window in the dashboards only fills after 30 days of data. In a fresh lab the 30-day ratio uses whatever data exists.
- Latency buckets are fixed in code; changing the 300 ms objective means adding a bucket boundary first.
