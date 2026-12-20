# Node USE alerts (`NodeCPUSaturation`, `NodeMemoryUtilizationHigh`, `NodeDiskWillFill`)

## What this means
USE method per node: **U**tilization (how busy), **S**aturation (work waiting), **E**rrors.
- `NodeCPUSaturation`: more than 2 runnable tasks per CPU for 10 minutes: work is queueing, latency follows.
- `NodeMemoryUtilizationHigh`: under 10% of memory available for 10 minutes: the kernel will start reclaiming, then OOM-killing.
- `NodeDiskWillFill`: at the last hour's rate a filesystem fills within 4 hours and is already under 15% free.

## Check
1. Grafana, dashboards **Node Exporter / USE Method / Node** (and **Cluster**): which resource, since when?
2. `kubectl top pods -A --sort-by=cpu` (or `memory`), or the same ranking in Prometheus on `container_cpu_usage_seconds_total`.
3. Disk: `kubectl debug node/<node> -it --image=busybox -- du -xh /host/var | sort -h | tail`.

## Fix
- Find the heaviest consumer and cap it (requests and limits) or scale out.
- Disk: remove what grows (logs, images: `crictl rmi --prune`), or expand the volume.
- Memory: raise limits only after finding out why usage grew.

## Verify
The expression in the alert is back under its threshold on the node dashboard and the alert resolves.
