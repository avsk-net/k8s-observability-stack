# Alertmanager misrouting (`AlertWithoutRoutingLabel`, `AlertmanagerNotificationsFailing`)

## What this means
The quietest failure there is: an alert fires, Alertmanager is healthy, and nobody is told.
- `AlertWithoutRoutingLabel`: an alert has no `severity` Alertmanager routes on (missing, or a typo like `pagee`). It falls through to
  the `unrouted` receiver instead of paging or ticketing anyone.
- `AlertmanagerNotificationsFailing`: Alertmanager cannot deliver to a receiver (webhook down, bad URL, expired token). The alert
  about this is itself routed through the same machinery, so it may not arrive either: pair it with an external dead man's switch.

## Check
1. Which alert? The `offending_alert` label of `AlertWithoutRoutingLabel` names it.
2. `make routing-test` (amtool): shows where each label set goes. Add the offending labels as a new case.
3. Delivery: Alertmanager UI `/#/status` and the metrics `alertmanager_notifications_failed_total` by `integration`.
4. Is the `Watchdog` alert still arriving at its receiver? If not, the whole path is broken, not one route.

## Fix
- Missing or misspelled severity: fix the rule. Keep the `unrouted` receiver and keep it noisy: a silent default is how alerts vanish.
- Failing receiver: fix the endpoint or credentials, then check Alertmanager retries delivered the backlog.
- Add the missing case to `scripts/test-routing.sh` so it cannot regress.

## Verify
`make routing-test` passes; the alert reaches the `page` or `ticket` receiver; `unrouted` stays empty.
