# ADR 0003: What the lab is, and what it is not

Status: accepted.

| Choice in the lab | Why | What production would use |
|---|---|---|
| **One kind node** | The stack alone is about 5 GB of images and every extra node duplicates them; this laptop has little free disk. So the "USE per node" dashboards show one node. | 3+ nodes across zones |
| **Prometheus with a 2 Gi local volume, 6 h retention, single replica** | Enough to show retention and size limits. | 2 replicas, or Thanos/Mimir with object storage for long-term data and HA |
| **Loki single binary, filesystem storage, no replication** | The smallest real Loki. 24 h retention. | Loki in simple-scalable or distributed mode on object storage |
| **Tempo single binary, local storage, 1 h retention, 1 Gi memory limit, plain manifest** | The upstream `grafana/tempo` Helm chart is deprecated; `tempo-distributed` needs object storage and a dozen pods. | `tempo-distributed` with object storage |
| **No authentication in front of Loki, Tempo, Prometheus** | Only reachable inside the cluster or through `kubectl port-forward`. Grafana has a random admin password written to the git-ignored `.lab/`. | SSO in front of Grafana; authenticated, multi-tenant backends |
| **Alerts delivered to an in-cluster webhook sink** | See ADR 0002. | Telegram/Slack/PagerDuty, plus an external dead man's switch |
| **Faults are injected by the caller** (`?fail=1&delay_ms=400`) | A drill changes traffic, not the service, so there is no pod restart or shared state. | Chaos tooling or real incidents |
| **kind scrapes only what it exposes**: etcd, scheduler, controller-manager and kube-proxy are not scraped | They bind to 127.0.0.1 in kind, so scraping them would produce permanent TargetDown noise. Their default rules are off. | All control-plane components scraped |

Tempo's memory limit was found the hard way: at 100% sampling and 20 to 30 requests per second, 512 Mi was **OOMKilled while compacting about three hours of traces**
and the pod crash-looped. Production answers are sampling (head or tail), shorter local retention, or the distributed deployment; the lab just gives it 1 Gi and keeps one hour.

## Things that are real
Prometheus, Alertmanager, Grafana, Loki, Tempo and the OpenTelemetry Collector are the real components, pinned to exact versions. The SLO maths, the
alert rules, the routing and the log-to-trace linking are the actual mechanisms, tested with promtool, amtool and an end-to-end script.

## Things that are not proven
- Behaviour under real load or real cardinality (the drills use thousands of series, not millions).
- A truly full disk. The storage drill lowers the *size limit* below current usage; it does not fill a disk, because that would take down this machine.
- Delivery to a real Telegram or Slack account.
- Scaling Prometheus: the interview answer is sharding, federation and remote write; none of it is built here.
