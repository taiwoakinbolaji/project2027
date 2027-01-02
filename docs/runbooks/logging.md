# Centralised logging

The [security events runbook](security-events.md) owns the audit reader,
Falco pilot, Loki ruler and security dashboard checks. Without the opt-in
collectors expect missing-source alerts. Confirm coverage separately with
`make security-status`.

```text
Pod stdout/stderr → containerd CRI file inside one K3d node
  → Alloy on that node → loki.logging.svc:3100 → one Loki process → local-path PVC
Grafana Explore → internal Loki API ← metrics scrape by Prometheus
Prometheus → each Alloy pod on 12345
```

## Install and verify logging

Start in a clean, reviewed main checkout with the [first installation](monitoring.md#first-installation)
complete. The [shared helpers](../../scripts/lab-shell.sh) add `logging` for
this namespace. The monitoring Application stages
the Loki, Alloy and security PodMonitors and the [Grafana proxy](../../observability/grafana/values.yaml)
before the targets exist. On an existing installation this config file is a
subPath mount, so schedule a brief Grafana Recreate on the **same** PVC.
Prometheus stays the default. Wait to use Loki in Explore until ingestion starts.

```sh
source scripts/lab-shell.sh
make status
make validate-argocd validate-monitoring validate-logging
argo get applications,appprojects
lab get ns logging --ignore-not-found
lab get ds,sts -A
lab get sc local-path
make monitoring-resources
```

Expect three Ready ARM64 nodes, healthy monitoring, working NetworkPolicy
enforcement, no other log shipper or conflicting objects and sufficient VM
headroom. Inspect existing resources before rerunning. Validation downloads
checksum-pinned charts and temporary native validators (unzip required on
macOS ARM64 or Linux AMD64), renders for K3s, checks policy and schemas and
runs `loki -verify-config` and `alloy validate` on the actual ConfigMaps.

Apply the operator boundary before allowing workloads. Review the scoped
[writer](../../environments/local/logging/access.yaml) and
[traffic rules](../../environments/local/logging/network.yaml) first.

```sh
lab apply -f environments/local/logging/namespace.yaml
lab apply -f environments/local/logging/network.yaml
lab apply -f environments/local/logging/access.yaml
make logging-init
argo apply -f environments/local/projects/logging.yaml
logging get networkpolicy,role,rolebinding
```

Expect five policies, including both optional sensor policies, one writer and binding, and a private position
directory on each node. Init refuses unexpected owners and symlinks. Repeat
it after adding or replacing a node. Keep Argo CD as sole writer. Never
install these charts independently. Register **one at a time** on first
install. Compare paused first, checking resolved revisions, names, namespace
and the Argo CD diff. Rerun the get until comparison finishes.

```sh
preview_logging() {
  case "$1" in loki|alloy|tempo) ;; *) return 1 ;; esac
  lab patch --local -f "environments/local/applications/$1.yaml" --type=merge \
    -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | argo create -f -
}
inspect_logging() {
  argo get application "$1" -o json | jq '.status | {sync,health,conditions,
    resources:[.resources[]? | {kind,name,namespace,status,requiresPruning}]}'
}
preview_logging loki
inspect_logging loki
```

Expect eight missing Loki resources including the security rule ConfigMap,
no errors, shared resources or pruning.
Activate the [Loki Application](../../environments/local/applications/loki.yaml)
and wait for one Ready pod and Bound claim before enabling any sender.

```sh
argo apply -f environments/local/applications/loki.yaml
argo wait --for=jsonpath='{.status.sync.status}'=Synced application/loki --timeout=5m
logging rollout status sts/loki --timeout=5m
argo wait --for=jsonpath='{.status.health.status}'=Healthy application/loki --timeout=5m
inspect_logging loki
logging get pod/loki-0 pvc/storage-loki-0
preview_logging alloy
inspect_logging alloy
```

Check sync **before** health. The Application can briefly report Healthy while
its first pod is still starting. The rollout waits for the Loki readiness probe.
Expect Loki Synced/Healthy and only four missing Alloy objects (account,
configuration, Service, DaemonSet). Stop on unexpected differences. Then activate
[Alloy](../../environments/local/applications/alloy.yaml).

```sh
argo apply -f environments/local/applications/alloy.yaml
argo wait --for=jsonpath='{.status.sync.status}'=Synced application/alloy --timeout=5m
logging rollout status ds/alloy --timeout=5m
argo wait --for=jsonpath='{.status.health.status}'=Healthy application/alloy --timeout=5m
inspect_logging alloy
logging get pods -o wide
make logging-status
make monitoring-targets
make monitoring-resources
```

Allow at least two scrapes after both Applications are registered. Expect Synced/Healthy, one ready Alloy on each
node including the server, Loki passing its HTTP `/ready` probe, positive
ingestion and four added scrape targets. Use the [recovery guide](monitoring.md#recover-grafana-access) for proxy or authentication failures.

## What reaches Loki

[Alloy](../../observability/alloy/values.yaml) uses the node name from the
Downward API. It matches only local
`/var/log/pods/<namespace>_<pod>_<uid>/<container>/<restart>.log` files
in kube-system, argocd, monitoring, platform-lab and sealed-secrets. This covers Traefik,
CoreDNS, Argo CD, Prometheus, Grafana, Alertmanager and Nginx when they emit.
For sealed-secrets only, Alloy replaces the entire message with a fixed event
marker before forwarding. Inspect metrics for the result of reconciliation.
The general pipeline excludes K3s processes outside Pods and the logging
stack itself. A separate Falco file match and the dedicated API reader
send selected fields through the [security pipelines](security-events.md).
There is no second scrape through /var/log/containers or the Kubernetes API.

- UID 473, GID 0 permits traversal of the 0750 pod root and reading 0640
  root-group files. This read-only mount can see **all** pod logs on its node.
  Restrict who may change the DaemonSet. No privileged mode, Linux capabilities,
  API token, host root, Docker socket or macOS log mount is needed.
- CRI decoding recovers timestamps, stdout/stderr and partial lines. The
  pipeline excludes backfill older than one hour, suppresses credential-like
  and email lines, masks query strings and IPv4 and limits successful Nginx
  probe noise to about one per minute per pod. Filters can miss sensitive
  fields or drop useful context. Sanitize at source, control Grafana access
  and never paste raw output in tickets.
- Index cluster, namespace, app (pod name minus standard controller suffixes),
  container and node. Three node names are cheap and useful for placement.
  The app is a naming heuristic. Check it when adding new workload patterns.
  For ordinal names, strip only the final number during processing to
  preserve names like `argocd-application-controller`. Changing discovery
  labels also changes the position key and can cause replay.
  Pod and optional JSON level are structured metadata. Keep filenames, IDs,
  users and timestamps out of the index. The [trace pipeline](tracing.md) shares
  Alloy but has its own receiver, processor limits and queue.
- The only writable host mount is `/var/lib/project2027-alloy` (473:0, 0700).
  Positions survive collector replacement on that node. Writes batch for 1s
  or 256 KiB, with ten retries backing off from 500ms to 30s including 429.
  Offsets are not delivery receipts. In-memory batches can be lost, crashes
  may replay lines and kubelet rotation can remove unread files. Never erase
  positions to test recovery. Kubelet rotation limits local files independently
  of Loki retention.

[Loki](../../observability/loki/values.yaml) runs distributor, ingester, querier
and compactor together. One filesystem copy with WAL, TSDB v13 daily indexes,
chunks and compaction markers shares a 5Gi claim. The [compactor](https://grafana.com/docs/loki/latest/operations/storage/retention/)
compacts indexes every ten minutes and schedules retention separately.
After 72h, deletion follows index removal by at least two hours.
[Verify both steps](#verify-loki-retention) before relying on expiration. Keep headroom for the WAL, indexes and compaction. local-path
shares VM disk and the request imposes no hard quota. Unlike distributed
deployments with replicated ingesters, independent query capacity and shared
object storage, this lab loses access when its storage node fails.

## Query and diagnose logs

Open [Explore](https://grafana.localhost:8443/explore), select **Loki**
(UID `loki`), **Code**, last 15 minutes and run one expression at a time.
Check [proxy health](https://grafana.localhost:8443/api/datasources/uid/loki/health)
in the signed-in browser. Expect a successful connection. Start with counts,
then narrow by namespace, application and severity. Use JSON parsing only on
matching records. An empty match is valid on quiet workloads.

```logql
sum by (namespace) (count_over_time({cluster="project2027"}[15m]))
{namespace="kube-system", container="traefik"}
{namespace="platform-lab", app="nginx"}
{namespace="argocd"} |= "error"
{namespace=~"argocd|monitoring"} |~ "(?i)warn|timeout|error"
{cluster="project2027"} | json | __error__=""
sum by (app) (rate({cluster="project2027"}[5m]))
sum by (namespace) (bytes_rate({cluster="project2027"}[5m]))
```

Compare timestamps with the incident window, expand a row for pod metadata
and correlate with the same time range in Prometheus. Compare active file
targets with node placement. Repeated text alone does not establish duplicates.
Check for two collectors on the same node or the same timestamp, pod,
container, stream and line appearing twice. After an approved collector
rollout, repeat a fixed historical range and check fresh counts separately.

Use **Prometheus** for pipeline health. Inspect a five-minute window. Look
for four healthy targets, steady traffic, bounded stream growth and low
latency. Distinguish filter drops from delivery failures. A never-used error
counter can be absent. Existing target and workload alerts still apply.

```promql
up{job=~"monitoring/(alloy|loki)"}
sum(rate(loki_distributor_bytes_received_total[5m]))
sum by (reason) (increase(loki_discarded_samples_total[5m]))
sum(loki_ingester_memory_streams)
histogram_quantile(0.95, sum by (le,route) (rate(loki_request_duration_seconds_bucket[5m])))
sum by (pod) (loki_source_file_files_active_total)
sum by (pod) (rate(loki_write_sent_entries_total[5m]))
sum(increase(loki_write_batch_retries_total[5m]))
sum by (reason) (increase(loki_write_dropped_entries_total[5m]))
sum by (reason) (increase(loki_process_dropped_lines_total[5m]))
```

The stack requests 175m CPU and 448Mi across four pods. Combined limits
are 1.2 CPU and 1536Mi. At 1 MiB/s sustained the ingestion guard would
still overwhelm the disk. Compare measured daily growth against three days
plus working space. Use `make monitoring-resources` for actual directory sizes,
VM pressure and pod usage, particularly if kubelet volume stats are absent.
Investigate before 70% of the claim budget is used. Reduce noisy sources
first. Keep queries narrow (two concurrent, 1,000 entries, Grafana 500 lines).

## Verify Loki retention

Check a known populated interval twice. On a fresh install choose a time
after ingestion has started, record the UTC time, positive result and
claim UID privately, then repeat with the **same** values after the window.
The original lab returned 1,015 entries for the ten minutes ending
`2027-01-01T17:33:00Z`. Use this example only on that installation.

Use the [logging functions](#install-and-verify-logging) and the existing
authenticated Grafana proxy. Confirm the claim and the live data path
before comparing the same historical window with a recent one.

```sh
set -o pipefail
private="$HOME/.config/project2027/monitoring"
logging get pvc storage-loki-0 -o custom-columns='UID:.metadata.uid,PV:.spec.volumeName,STATUS:.status.phase'
make logging-status
make monitoring-targets
loki_count() {
  curl -q --noproxy '*' --cacert "$HOME/.config/project2027/project2027-ca.crt" --netrc-file "$private/netrc" \
    -fsSG https://grafana.localhost:8443/api/datasources/proxy/uid/loki/loki/api/v1/query \
    --data-urlencode 'query=sum(count_over_time({cluster="project2027"}[10m]))' \
    --data-urlencode "time=$1" |
    jq -e 'select(.status=="success" and .data.resultType=="vector") |
      if .data.result==[] then 0 else (.data.result[0].value[1]|tonumber) end'
}
loki_count 2027-01-01T17:33:00Z
loki_count "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
```

In Prometheus check the time since the last retention pass, run outcomes,
pending markers and completed marker files. Compare counter increases
with a baseline recorded before expiration. A pending count of zero by
itself cannot distinguish successful sweeping from an idle system.

```promql
time() - loki_compactor_apply_retention_last_successful_run_timestamp_seconds
loki_compactor_apply_retention_operation_total
loki_boltdb_shipper_retention_sweeper_marker_files_current
loki_boltdb_shipper_retention_sweeper_marker_files_deleted_total
```

Allow 72h from the end of the sample, time
for chunk flush, index processing and a retention pass, then at least 2h
for asynchronous deletion. Recheck later if the Mac slept or the VM was
stopped. The query length limit bounds the span of a request. It does
not establish expiration. A failed request, a replacement PVC, absent
fresh data or a shorter query lookback makes an empty result inconclusive.

Verify two outcomes separately on the same volume.

1. **Searchability.** A successful historical zero alongside fresh data
   shows the original window is no longer searchable. Verify the retention
   settings with [recovery checks](#recover-logging).
2. **Physical cleanup.** Check recent successful retention passes, sweeper
   progress, completed marker files, chunk deletion counters when present
   and any failures. Account for counter resets on restart. Compare
   `make monitoring-resources` over time. Continued ingestion can increase
   directory size even during deletion. Without evidence of deletion,
   record physical cleanup as unverified. Inspect the compactor and disk
   headroom before intervening. Never delete files or shorten retention
   to make the check pass.

## Recover logging

```sh
make monitoring-diagnose
logging get ds,sts,pvc,networkpolicy
logging get pods -o wide
inspect_logging loki
inspect_logging alloy
logging get configmap loki -o json | jq -r '.data["config.yaml"]' | grep -E 'retention_|compaction_interval'
```

- For Pending pods inspect events, PV node affinity, local-path, VM capacity
  and position directory ownership. Restore the original node before moving
  data. Never delete a PVC to clear Pending.
- For empty queries compare targets and ingestion first. Check time range,
  file permissions, allowed namespaces, probe filtering and collector
  placement. Check DNS and policies for timeouts, 429 for rate limits and
  discarded samples for invalid timestamps. Do not open an Ingress to debug.
- For upgrades verify ARM64 indexes, chart and validator hashes, run
  `make validate` and review both rendered changes and schema compatibility.
  Values follow protected main. Reapply changed Application pins explicitly,
  Loki first, then Alloy. Keep historical schema periods intact. Pause both
  with `argo patch application NAME --type=merge -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}'`
  (substitute alloy then loki) before exceptional manual recovery.
- Before storage changes obtain downtime approval, quiesce writes and back up
  the complete consistent volume including WAL and markers off-node. Keep
  position data separately. Revert incompatible Git changes by reviewed PR,
  restore a compatible backup if needed and reapply the approved Application
  files in install order. Recheck health, existing PVC identity, historical
  and fresh queries. A retained claim cannot survive complete K3d deletion.
  No automatic prune or cascading deletion is enabled.
