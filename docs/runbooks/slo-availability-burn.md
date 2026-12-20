# SLO burn: availability (`ObsdemoAvailabilityBudgetBurn`)

## What this means
More than the allowed share of `obsdemo` requests are failing with 5xx. The SLO is 99.5% over 30 days, so the budget is 0.5%.
**Page** = burning at 14.4x or 6x the sustainable rate: at that pace the month's budget is gone in about 2 days or 5 days.
**Ticket** = a slower burn (3x or 1x). The page twin inhibits the ticket for the same SLO.

## Check
1. Grafana, dashboard **RED: service**, panel *Errors*: is it all routes or one? Is it all pods?
2. Same dashboard, *Logs*: filter on `status_code=500`; click a `trace_id` to open the trace and see which span failed.
3. `kubectl -n demo get pods`, `kubectl -n demo rollout history deploy/obsdemo`: did a deploy just happen?
4. Dependencies: the `charge-payment` span is where a downstream failure would show.

## Fix
- A bad deploy: `kubectl -n demo rollout undo deploy/obsdemo`. Roll back first, debug after.
- One failing pod: delete it; the Deployment replaces it.
- In the lab, the fault is injected on purpose: `kubectl -n demo exec deploy/loadgen -- ...` (see `make trigger-errors`). Reset with `make trigger-reset`.

## Verify
`slo:sli_error:ratio_rate5m` is back near 0 within minutes, **but the page stays active for up to about 30 minutes**: the 6x rule also requires its
30-minute window to fall under 3%, and the failed requests stay inside that window until they age out. This is by design (it stops a flapping service
from paging and resolving repeatedly); do not silence it just because the graph looks fine. Seen in the lab: after a 40-second total outage the 5 m ratio
was 0 while the 30 m and 1 h ratios stayed at 4% for the next half hour. The `resolved` notification arrives when the page clears.
