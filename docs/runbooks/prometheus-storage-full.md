# Prometheus storage near its limit (`PrometheusStorageNearRetentionLimit`)

## What this means
Blocks + WAL + head chunks are above 85% of `retentionSize`. Prometheus enforces the size limit by deleting its **oldest blocks**.
It cannot shrink the WAL or the head. If those alone approach the limit, retention deletes everything it can and you still sit at the
limit: history shrinks to almost nothing even though `retention` says hours. A truly full disk is worse: compaction fails and the
WAL can corrupt (`prometheus_tsdb_compactions_failed_total`, `prometheus_tsdb_wal_corruptions_total`).

## Check
1. `prometheus_tsdb_storage_blocks_bytes`, `prometheus_tsdb_wal_storage_size_bytes`, `prometheus_tsdb_head_chunks_storage_size_bytes`
   against `prometheus_tsdb_retention_limit_bytes`.
2. `prometheus_tsdb_head_series`: a cardinality problem is the usual cause (see the [cardinality runbook](cardinality-explosion.md)).
3. `prometheus_tsdb_size_retentions_total`: it increasing means retention is already deleting blocks.
4. `kubectl -n monitoring exec kps-prometheus-0 -c prometheus -- df -h /prometheus`.

## Fix
- Cardinality: fix the cause first; more disk only delays it.
- Genuine growth: raise the PVC (`prometheusSpec.storageSpec`) and `retentionSize`, in that order, keeping the limit at about 80%
  of the volume so retention acts before the disk fills.
- Reduce `retention`, or ship long-term data to remote storage (Thanos, Mimir) so local retention can stay short.

## Verify
The ratio in the alert expression is under 0.85 and `prometheus_tsdb_size_retentions_total` stops increasing.
