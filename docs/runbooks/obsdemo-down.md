# `ObsdemoDown`: no obsdemo target is up

## What this means
Prometheus has no successful scrape of any `obsdemo` pod for a minute. Either nothing is running, or something is running and the
scrape is being **rejected** (a sample-limit breach looks identical from the outside, and is the most surprising cause).

## Check
1. `kubectl -n demo get pods -l app=obsdemo`: running and ready?
2. Is `ObsdemoScrapeSampleLimitExceeded` also firing? If yes, the pods are fine and the metrics endpoint is returning too many series:
   follow the [cardinality runbook](cardinality-explosion.md).
3. Prometheus targets page: `make prometheus` then open `/targets`, read the error text for the obsdemo targets.

## Fix
- No pods: `kubectl -n demo rollout status deploy/obsdemo`; look at `describe pod` for image or probe errors.
- Pods fine, scrape rejected: reduce the metric's cardinality (see the other runbook).

## Verify
`sum(up{job="obsdemo"})` equals the replica count, and the alert resolves.
