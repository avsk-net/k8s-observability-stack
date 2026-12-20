# SLO burn: latency (`ObsdemoLatencyBudgetBurn`)

## What this means
More than 5% of `obsdemo` requests take longer than 300 ms. The SLO is 95% under 300 ms over 30 days. Page and ticket levels work as in
the availability runbook.

## Check
1. **RED: service**, panels *Duration* (p50/p95/p99) and *Requests slower than 300 ms*. Is the whole distribution shifted (resource
   starvation, a slow dependency) or only the tail (a few slow requests)?
2. Open a slow trace from the logs panel. The span with the long bar is the culprit (`reserve-stock`, `charge-payment`, or neither:
   then it is the service itself or the network).
3. `kubectl top pods -n demo` and the node's **USE** dashboard: CPU saturation shows as high load per core.

## Fix
- Saturated pods: `kubectl -n demo scale deploy/obsdemo --replicas=4`, then find out why load or cost grew.
- Slow dependency: fail over or shed load; the trace names it.
- In the lab the delay is injected on purpose (`make trigger-latency`); reset with `make trigger-reset`.

## Verify
*Requests slower than 300 ms* is back under 5%. As with availability, the page clears only when the 30-minute window does, so expect up to about 30 minutes before `resolved`.
