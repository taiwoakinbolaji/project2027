# Local Kubernetes monitoring

Start in the repository root on macOS after [infrastructure setup](infrastructure-setup.md)
and [Argo CD](argocd.md). Use a clean checkout of reviewed main. Stop on
unexpected results. The [ownership decision](../decisions/0004-local-gitops.md#monitoring-ownership)
separates one-time privileged steps from continuous delivery.

## First installation

Use zsh or Bash. Confirm the dedicated target, chart checks and local utilities.

```sh
set -o pipefail
k() { kubectl --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 "$@"; }
m() { k -n monitoring "$@"; }
a() { k -n argocd "$@"; }
command -v htpasswd openssl
make status
make argocd-status
k get sc local-path
k get crds -o name | grep monitoring.coreos.com
k get ns monitoring --ignore-not-found
k get pvc,ingress -A
a get appprojects,applications
make validate-argocd validate-monitoring
```

Expect three Ready ARM64 nodes, local-path, a Healthy Nginx Application
and no conflicting claims, hosts, namespace or Operator CRDs (grep exits 1
on no matches). If resources exist, check their owners before continuing.
Use OpenSSL with `-addext` and macOS htpasswd with bcrypt. If needed run
`brew install openssl httpd` and select the installed binaries on PATH.
The chart supports Kubernetes >=1.25 including this K3s 1.37.4 cluster.
The eight [image indexes](../../observability/prometheus/values.yaml) include
Linux ARM64 and AMD64. Validation checks Helm output, strict Kubernetes,
Operator and Traefik schemas, policy and rules without a live cluster.

Review the CRDs from the same checksum-verified archive as CI. Use
server-side apply for large schemas. Never force a field conflict.
A diff exit of 1 means changes, higher means an error.

```sh
crds=$(mktemp)
make -s monitoring-crds > "$crds"
k apply --dry-run=server --server-side --field-manager=project2027-crds --validate=strict -f "$crds"
k diff --server-side --field-manager=project2027-crds -f "$crds"
```

After reviewing the additions, install the definitions first. Wait for API
discovery before installing the scoped [permissions](../../environments/local/monitoring/access.yaml)
and private inputs. The Grafana claim waits for its first consumer.

```sh
k apply --server-side --field-manager=project2027-crds -f "$crds"
k wait --for=condition=Established --timeout=90s -f "$crds"
k apply -f environments/local/monitoring/namespace.yaml
k apply -f environments/local/monitoring/access.yaml
make monitoring-init
m get pvc
make argocd-upgrade
make argocd-status
a apply -f environments/local/projects/monitoring.yaml
```

Initialization creates missing TLS, bcrypt, Grafana and [routing](#change-routing-safely)
Secrets without overwriting existing ones. Back up the private directory
below in encrypted storage immediately. Helm updates the Argo CD controller's
read permissions and discovery filter. The monitoring writer has no
cluster writes or delete verb. The Operator can manage Secrets and
StatefulSets in monitoring. Only trusted admins should modify this namespace.
For a private repository repeat [read-only repository setup](argocd.md#local-dashboard-and-repository-access)
for project `monitoring`. The public Helm repository needs no credentials.

Create the Application paused once. Wait for comparison and inspect its
resource list and the Argo CD diff. Expect only new namespaced objects in
monitoring, no conflicting owners, credentials, RBAC or deletion requests.

```sh
k patch --local -f environments/local/applications/monitoring.yaml --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | a create -f -
a get application monitoring -o json | jq '.status | {sync,conditions,resources}'
```

If the comparison is clean apart from missing new resources, activate the
reviewed policy. A first apply can warn about a missing last-applied annotation.
Argo CD applies NetworkPolicy and authentication middleware first, then
renders the stack and routes. The Operator creates both StatefulSets.
Never run Helm install for this stack.

```sh
a apply -f environments/local/applications/monitoring.yaml
make monitoring-status
make argocd-verify
```

Allow several minutes for pulls and scrapes. Expect Synced/Healthy on
the chart version and Git SHA, three Ready exporter pods, single instances
of all other components, two Bound claims and unchanged Nginx health.

## Private access

Traefik terminates TLS on the existing loopback port. Argo CD keeps its
separate TLS passthrough. Verify names, dates, fingerprint and authentication
without printing credentials. Use the [local URLs](../../README.md#local-monitoring).

```sh
private="$HOME/.config/project2027/monitoring"
openssl x509 -in "$private/monitoring.crt" -noout -dates -fingerprint -sha256
for host in prometheus grafana alertmanager; do
  dscacheutil -q host -a name "$host.localhost"
  curl --noproxy '*' --cacert "$private/monitoring.crt" -sS -o /dev/null \
    -w "$host %{http_code}\n" "https://$host.localhost:8443/"
done
make monitoring-targets
```

Expect loopback, two 401s and Grafana redirecting to login. The target
check uses the local netrc and certificate, checks job counts, unique URLs,
Alertmanager discovery and readiness, and Grafana's Prometheus data source.
For browser use verify the fingerprint and trust only the matching certificate
for SSL in your login Keychain if appropriate. Never disable TLS verification.
On a private Mac with clipboard sharing disabled, copy one password at a time.
Clear the clipboard after each paste.

```sh
pbcopy < "$private/metrics"    # observer for Prometheus and Alertmanager
pbcopy < /dev/null
pbcopy < "$private/grafana"    # admin for Grafana
pbcopy < /dev/null
```

BasicAuth authenticates the user. The name observer grants no special
read-only role. Treat Alertmanager access as sensitive because a user can
silence alerts. Prometheus admin API is off. NetworkPolicy permits ingress
from Traefik to the three UI ports, Grafana to Prometheus and Prometheus to
scrape and notify. Internal traffic uses Services and EndpointSlices.
Node Exporter runs with host networking and read-only host mounts for the
K3d Linux node root, /proc and /sys. It needs neither privileged mode nor
host PID access. A TLS proxy on 9100 authenticates projected tokens and
checks Kubernetes authorization before forwarding to loopback.

## Grafana dashboards

Sign in through [private access](#private-access). Open
[Project2027 · Platform overview](https://grafana.localhost:8443/d/project2027-platform)
under **Dashboards → Project2027**. Start with all filters, the last hour
and one-minute refresh. Expect 23 panels across five sections. A new
installation needs several scrapes for rates and five minutes for the
recorded CPU averages.

### Follow a symptom

1. Check **Targets up** against [target coverage](#start-with-coverage).
   A disappeared target can leave 100% of the remainder healthy. Compare
   **Nodes ready** with the expected three nodes. Look for unready pods
   even when their phase is Running. Deployment and StatefulSet shortfalls
   sum positive gaps per controller, so surplus replicas cannot hide a gap.
2. Select **Namespace → platform-lab**, then **Workload → nginx**.
   Expect two running pods at steady state. Namespace scopes pod counts,
   replica gaps, restarts, resource totals and claims. Workload narrows
   the budget graphs only. Each line shows the highest individual
   container percentage per workload at each time. A missing or zero
   budget has no ratio. Compare with the Pod detail before resizing.
3. Select one **Node**. Readiness and the CPU, memory and filesystem
   gauges now show that node. Claims also require a matching node.
   Select both agents and add monitoring to the namespace selection.
   Workloads should repopulate. Gauges show the maximum across the
   selection. Never add capacities across these shared VM views.
4. Keep the cluster-wide Argo CD, scrape, API and Traefik panels visible
   for context. Compare application sync and health separately. Inspect
   **Slowest scrape by job** against the 10s timeout and rule failures
   against [Rules](https://prometheus.localhost:8443/rules).
5. Use **RED** for services. Check request **rate**, server **errors**
   and p95 **duration** together. Check **USE** for resources. Start
   with **utilisation**, inspect **saturation** such as load per CPU and
   throttling, then investigate **errors** such as packet drops or failed
   scrapes. Use the links below to narrow the cause.

Green readiness and scrape stats require 100% of observed entries.
Shortfalls and rule failures turn red above zero. Restarts draw attention
in amber. Utilisation gauges change at 75% and 90%. These colours only
guide inspection. No alerts are created. Zero means a measured value.
**No data** can mean an inapplicable filter (no StatefulSet or claim in
platform-lab), an unavailable exporter or insufficient samples. A quiet
backend has no p95. Error rates use zero only for services with a sampled
request rate. Check the same time window in Explore before drawing conclusions.

### Upstream detail views

The overview links preserve time and let each dashboard set its own
variables. Find these unmodified definitions in **Kubernetes and Prometheus**.

| Dashboard | Use it to inspect |
| --- | --- |
| [Cluster](https://grafana.localhost:8443/d/efa86fd1d0c121a26444b636a3f509a8) | Cluster compute totals and namespace breakdown |
| [Namespace](https://grafana.localhost:8443/d/85a562078cdf77779eaa1add43ccec1e) | Pod consumption within a namespace |
| [Pod](https://grafana.localhost:8443/d/6581e46e4e5c7ba40a07646395ef7b23) | Containers, budgets, pressure and throttling |
| [Workload](https://grafana.localhost:8443/d/a164a7f0339f99e89cea5cb47e9be617) | Deployment or StatefulSet pods by owner |
| [Node](https://grafana.localhost:8443/d/7d57716318ee0dddbac5a7f451fb7753) | Linux CPU, memory, filesystems, network and disk I/O |
| [USE](https://grafana.localhost:8443/d/fac67cfbe174d3ef53eb473d73d9212f) | Resource utilisation and contention per instance |
| [Prometheus](https://grafana.localhost:8443/d/9fa0d141-d019-4ad7-8bc5-42196ee308bd) | Discovery, scrape timing, ingestion and query cost |

During assessment both network drop queries in USE suppressed measured
zeroes with `!= 0`. The API server dashboard relies on disabled SLO
rules and filtered histograms, workqueue and process metrics. Use the
overview's HTTP status rates instead. CoreDNS runs without a selected
scrape job here. Its internal metrics are unavailable. The PVC gauge
reports the [backing filesystem](#local-volumes). None of these gaps
requires another dashboard or a change to collection.

### Inspect the data path and queries

Traefik terminates HTTPS. Grafana proxies the read-only configured
data source UID `prometheus` to `http://lab-prometheus.monitoring.svc:9090`.
In a signed-in browser open [data source health](https://grafana.localhost:8443/api/datasources/uid/prometheus/health)
and expect status OK. Run `sum(up)` in Explore and compare with Prometheus.
If the CLI returns 401 but this succeeds, check the [saved login](#start-with-coverage).
Keep passwords out of Git and command arguments.

To see the exact queries, units and legends from the
[overview JSON](../../observability/prometheus/resources/dashboards/platform.json)
run this from the repository root.

```sh
jq -r '.panels[] | .title as $title | .targets[]? |
  [$title, .legendFormat, .expr] | @tsv' observability/prometheus/resources/dashboards/platform.json
```

Expect 25 rows. Use **Inspect → Query** on a panel for its expanded
expression. Grafana substitutes multi-select regexes and sizes
`$__rate_interval` using the 30s data source interval. The
[PromQL guide](#verify-collection) explains the recorded node and
container metrics, counter resets, histogram buckets and matching labels.
The overview joins exporter instances to node names through `node_uname_info`
and attaches workload owners using `namespace_workload_pod:kube_pod_owner:relabel`.
Start with one workload and a short time range for expensive joins.
The instance caps refresh frequency at once per 30 seconds.

### Provision, verify and recover

The pinned chart emits 24 dashboard ConfigMaps. Its default discovery
sidecar is disabled. The [values](../../observability/prometheus/values.yaml)
project seven selected maps into one directory. The
[Kustomization](../../observability/prometheus/resources/kustomization.yaml)
packages the overview and reliability dashboard under the stable name `project2027-grafana`.
The `grafana_dashboard=1` label helps inventory these maps. Only mounted
files are loaded. Grafana 13.4.1 reads classic JSON schema 39 through two
[file providers](https://grafana.com/docs/grafana/latest/administration/provisioning/).
Both poll every 60s, block UI saves and prevent deletion on file loss.
Kubelet can refresh directory mounts in place. Provider or mount changes
recreate the single Grafana pod briefly, preserving its existing SQLite
claim. Check [backups](#upgrade-and-recover) before maintenance.

1. Edit the tracked JSON on a feature branch. Preserve its UID and data
   source. Run `make validate-monitoring` for the rendered ConfigMaps,
   mounted JSON, UIDs, links and PromQL syntax, then `make validate`.
   The pinned promtool formatter parses representative substitutions
   offline. Test actual data in Explore. Merge only after both CI checks.
2. With the [shell helpers](#first-installation), verify the reconciled
   revision, the deployment, both providers and the live JSON.
   ```sh
   make monitoring-status
   m rollout status deployment/monitoring-grafana --timeout=180s
   m get cm monitoring-grafana -o json | jq -r '.data["dashboardproviders.yaml"]'
   m get cm project2027-grafana -o json | jq -r '.data[] | fromjson | .uid'
   m logs deploy/monitoring-grafana -c grafana --since=10m | grep -i provisioning
   make monitoring-resources
   ```
   Expect Synced/Healthy on merged main, Ready Grafana, both paths,
   UIDs `project2027-platform` and `project2027-slo`, and no provisioning errors. A quiet log
   window is normal. Check Grafana against its 512Mi limit. A measured
   374Mi peak left little headroom under the previous 384Mi limit.
3. Allow kubelet propagation plus one polling cycle, reload the overview
   and repeat the filter and detail checks. After a maintenance restart
   use the same checks. A dashboard JSON change needs no forced restart.
4. For a missing dashboard check `m describe deployment monitoring-grafana`
   and `m get cm -l grafana_dashboard=1` for mount names. Inspect pod
   events with `make monitoring-diagnose`. Compare provider paths and
   JSON UIDs with Git. On a broken change revert the responsible commit
   through a checked PR and recheck the same UID after reconciliation.
   Automatic pruning is off. Removing a file alone can leave a stale
   dashboard. Review retirement separately. Never delete the PVC or
   reset credentials to restore a panel.

## Verify collection

Open [Prometheus Query](https://prometheus.localhost:8443/query) using
[private access](#private-access). Choose **Table** and run one expression
at a time. Each line stands alone except the multi-line ratio examples.
Use **Graph** for changes over time. The same PromQL works in
Grafana Explore with Prometheus selected. These are read-only checks.
No dashboard, test traffic or failure injection is required.

### Start with coverage

```promql
count by (job) (up)
sum by (job) (up)
up == 0
count by (job,instance,metrics_path) (up) > 1
absent(up{job="monitoring/traefik"})
min(count_over_time(up[5m]))
min(count_over_time(up[15m]))
```

Compare discovered and successful scrapes by job. A healthy lab has 21
targets in 10 jobs. The third expression lists failed targets. The fourth flags
repeated job, instance and path combinations for inspection. If an entire job
disappears it has no series to compare with zero. The fifth returns
1 only if the Traefik series is missing. Check monitor selectors, ports
and EndpointSlices with `make monitoring-diagnose` before blaming the app.
The last two check coverage for series present in each window.
At 30 seconds expect about 10 and 30 samples respectively. A scrape failure
still records an up sample. Gaps after sleep or a restart can distort rates.

There are eight ServiceMonitors and two [PodMonitors](../../observability/prometheus/resources/targets.yaml).
The six kubelet targets are three nodes times two paths, /metrics and
/metrics/cadvisor. Use `make monitoring-targets` to check unique URLs,
including separate reloader ports. A Grafana 401 **after** the target
list means the data source check could not authenticate if Alertmanager
readiness already returned OK. Verify the current
Grafana login separately. In Explore, run `up` against Prometheus to
check the data source with your signed-in session. The initial admin password file can become stale
after a password change. Re-running initialization preserves existing Secrets.

### Node and filesystem utilisation

```promql
100 * instance:node_cpu_utilisation:rate5m
100 * instance:node_memory_utilisation:ratio
100 * (1 - node_filesystem_avail_bytes{mountpoint="/var/lib/rancher/k3s"} / node_filesystem_size_bytes{mountpoint="/var/lib/rancher/k3s"})
```

The chart records CPU busy fraction from CPU seconds excluding idle, iowait
and steal, plus the fraction of total memory in use based on available
bytes. Multiply by 100 for percentages. The third line measures the fraction
unavailable to ordinary users, including reserved space. This mount existed
on all three nodes. Check `node_filesystem_size_bytes{fstype="ext4"}` if
paths change. Multiple mountpoints and node views share one Colima disk,
four CPUs and 8 GiB RAM. Never sum those views as independent capacity.

### From containers to namespaces

```promql
1000 * rate(container_cpu_usage_seconds_total{job="kubelet",metrics_path="/metrics/cadvisor",namespace="platform-lab",container="nginx"}[5m])
1000 * sum by (namespace,pod,container) (node_namespace_pod_container:container_cpu_usage_seconds_total:sum_rate5m{namespace="platform-lab",container!=""})
sum by (namespace,pod,container) (node_namespace_pod_container:container_memory_working_set_bytes{namespace="platform-lab",container!=""}) / 1024^2
1000 * sum by (namespace,pod) (node_namespace_pod_container:container_cpu_usage_seconds_total:sum_rate5m{namespace="monitoring",container!=""})
sum by (namespace,pod) (node_namespace_pod_container:container_memory_working_set_bytes{namespace="monitoring",container!=""}) / 1024^2
1000 * sum by (namespace) (node_namespace_pod_container:container_cpu_usage_seconds_total:sum_rate5m{container!=""})
sum by (namespace) (node_namespace_pod_container:container_memory_working_set_bytes{container!=""}) / 1024^2
```

The first line divides CPU seconds by elapsed wall time. One CPU-second
per second is one core. Multiply by 1,000 for millicores. Compare
with the next line, which reuses the chart's five-minute rate. Evaluation
times can differ by a scrape. Working set is a gauge in bytes. Divide by
1,048,576 for MiB. Filtering out empty container labels excludes pod
sandboxes here. Dropping container from the grouping combines sidecars with
their pod. Keeping only namespace gives the namespace total. Inspect a raw
sample first when changing filters. The recorded memory series retains
extra labels including image and ID.

### Compare usage with requests and limits

Each block returns the percentage per Nginx pod and container. Run the
whole block, including the denominator.

**CPU request**

```promql
100 * sum by (namespace,pod,container) (
  node_namespace_pod_container:container_cpu_usage_seconds_total:sum_rate5m{
    namespace="platform-lab",container="nginx"
  }
)
/ on (namespace,pod,container) (
  kube_pod_container_resource_requests{
    namespace="platform-lab",container="nginx",resource="cpu",unit="core"
  } > 0
)
```

**CPU limit**

```promql
100 * sum by (namespace,pod,container) (
  node_namespace_pod_container:container_cpu_usage_seconds_total:sum_rate5m{
    namespace="platform-lab",container="nginx"
  }
)
/ on (namespace,pod,container) (
  kube_pod_container_resource_limits{
    namespace="platform-lab",container="nginx",resource="cpu",unit="core"
  } > 0
)
```

**Memory request**

```promql
100 * sum by (namespace,pod,container) (
  node_namespace_pod_container:container_memory_working_set_bytes{
    namespace="platform-lab",container="nginx"
  }
)
/ on (namespace,pod,container) (
  kube_pod_container_resource_requests{
    namespace="platform-lab",container="nginx",resource="memory",unit="byte"
  } > 0
)
```

**Memory limit**

```promql
100 * sum by (namespace,pod,container) (
  node_namespace_pod_container:container_memory_working_set_bytes{
    namespace="platform-lab",container="nginx"
  }
)
/ on (namespace,pod,container) (
  kube_pod_container_resource_limits{
    namespace="platform-lab",container="nginx",resource="memory",unit="byte"
  } > 0
)
```

The numerator comes from cAdvisor and the denominator from kube-state-metrics.
Match by namespace, pod and container because the two exporters have different
job and instance labels. Use cores with cores and bytes with bytes. The
comparison keeps positive denominator values. Missing or zero budgets
produce no ratio. Inspect the denominator alone for absent requests, limits
or duplicate keys before changing the join. Include a cluster key in any
future multi-cluster query. A request guides scheduling and can be exceeded.
CPU limits can throttle bursts. Memory limits can lead to OOM kills and
working set alone cannot predict those.

### Restarts and replica health

```promql
sum by (namespace) (kube_pod_container_status_restarts_total)
sum by (namespace) (rate(kube_pod_container_status_restarts_total[5m]))
sum by (namespace) (increase(kube_pod_container_status_restarts_total[15m]))
sum by (namespace) (resets(kube_pod_container_status_restarts_total[15m]))
sum(kube_pod_container_status_waiting)
kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff"} == 1
sum by (phase) (kube_pod_status_phase == 1)
kube_deployment_status_replicas_available{namespace="platform-lab",deployment="nginx"}
kube_deployment_spec_replicas - on (namespace,deployment) kube_deployment_status_replicas_available > 0
```

Read the first four as current counters for existing containers, restarts/s,
estimated restarts in 15 minutes and observed counter resets. Apply counter
functions **before** aggregation so an individual reset stays visible.
Increase extrapolates and can be fractional. A counter decrease differs
from a container restart, which increments the counter. A new pod UID can
start a separate series. A healthy cluster can have historical restarts.

Check the waiting gauge and exporter health before interpreting an empty
reason result. No CrashLoopBackOff series was present during verification.
For a match inspect the affected pod's events and previous logs. The last
two queries show available Nginx replicas and only positive Deployment
shortfalls. A Deployment scaled to zero is healthy when zero are desired.

### Local volumes

```promql
kube_persistentvolumeclaim_resource_requests_storage_bytes{namespace="monitoring"} / 1024^3
kubelet_volume_stats_capacity_bytes{namespace="monitoring"} / 1024^3
100 * kubelet_volume_stats_used_bytes{namespace="monitoring"} / kubelet_volume_stats_capacity_bytes{namespace="monitoring"}
```

Compare the requested GiB with reported capacity and filesystem used %.
Both claims reported the same approximately 98 GiB filesystem during
verification despite 1 GiB and 5 GiB requests. These local-path metrics
cannot tell you the space used by each directory. Use
`make monitoring-resources` for per-directory usage and VM free space.
Dividing shared filesystem usage by an individual request is misleading.

### GitOps, HTTP traffic and latency

```promql
max by (name,sync_status,health_status) (argocd_app_info{job="monitoring/argocd"})
sum by (phase) (increase(argocd_app_sync_total[15m]))
sum by (service,code) (rate(traefik_service_requests_total{job="monitoring/traefik"}[5m]))
sum by (service) (increase(traefik_service_request_duration_seconds_count[15m]))
histogram_quantile(0.95, sum by (service,le) (rate(traefik_service_request_duration_seconds_bucket[15m])))
sum(increase(grafana_http_request_duration_seconds_count{handler="/api/health"}[15m]))
histogram_quantile(0.95, sum by (le) (rate(grafana_http_request_duration_seconds_bucket{handler="/api/health"}[15m])))
```

Expect one info series for each of nginx and monitoring. Read the labels
for sync and health. Zero sync operations in a quiet window is normal.
Traefik reports requests/s by backend and status. Compare the estimated
request count in each latency window with its p95 in **seconds**. Preserve
the cumulative bucket boundary `le` when aggregating classic histograms.
Estimate the percentile after adding bucket rates. Never average percentiles.
With no requests the estimate can be NaN. A handful of requests or coarse
buckets gives a weak estimate. Inspect a longer window with matching counts.

Traefik measures the backend route, including the Nginx Service when used.
Grafana measures its own health handler. These measure different paths.
`absent({__name__=~"nginx_.+"})` returned 1. The static Nginx application
has no native exporter, so its internal processing latency is unavailable.
K3s uses SQLite here and has no etcd target. Controller manager, scheduler
and proxy metrics bind to node loopback. Keep them private.

### Recording rules and collection cost

```promql
prometheus_tsdb_head_series
topk(5, count by (__name__) ({job!=""}))
sum by (job) (scrape_samples_scraped)
sum by (job) (scrape_samples_post_metric_relabeling)
max by (job) (max_over_time(scrape_duration_seconds[15m]))
sum(rate(prometheus_tsdb_head_samples_appended_total[5m]))
rate(process_cpu_seconds_total{job="lab-prometheus",endpoint="http-web"}[5m])
process_resident_memory_bytes{job="lab-prometheus",endpoint="http-web"} / 1024^2
```

Read the lines as series in the TSDB head, largest current families carrying
a job label, samples before and after filtering per scrape, slowest scrape
in seconds for each job, samples appended per second, process CPU cores
and resident MiB. Head series can include recently inactive data. Compare
scrape time with the verified 10-second timeout. Check **Status → TSDB
Status** for labels with many values. Limit broad counts to instant queries
on this small lab. Narrow by job and namespace before graphing long periods.

Inspect [Rules](https://prometheus.localhost:8443/rules) for the expressions,
evaluation errors and output labels. The pinned chart loaded 53 recording
and 134 alerting rules in 29 groups every 30 seconds. The node percentages
and container series above reuse existing calculations. The remaining
joins and histograms are exploratory. Recording each would store more
series continuously. The reliability dashboard shares 20 additional
recording rules. With six platform and two budget alerts, expect 73
recording and 142 alerting rules in total. If repeated queries
become expensive, measure query cost, remove unneeded dimensions and
follow [Prometheus rule naming](https://prometheus.io/docs/practices/rules/).
Use the monitoring namespace and `release: monitoring` selector. Validate
with `make validate-monitoring` and add promtool unit tests before a PR.

### Interpreting the first assessment

On 31 December 2026, Prometheus 3.17.0 showed about 26,500 head series
and 880 samples appended per second. The largest observed family was
`grpc_server_handled_total` from Argo CD (1,943 series). Check which
methods and result codes the team uses before reducing those labels.
The slowest scrape over 15 minutes took 2.34 seconds. Only 24 of about
30 expected samples were available for some targets in that window.
Check coverage before using the results for a service objective.

The Nginx pods used roughly 0.5m CPU and 4.5 MiB each. Comparing one pod
with its 50m CPU and 32 MiB memory requests gives about 1% and 14%.
The limits are 200m and 64 MiB, giving about 0.25% and 7%. This quiet
snapshot cannot establish safe lower limits. A zero Nginx request
increase explained its undefined latency estimate (`NaN`). Traefik estimated a Grafana
route p95 of about 4.5 seconds, compared with 18 ms for Grafana’s own
health handler. These cover different request populations. Use the following to identify
where the most total HTTP processing time accumulated (seconds) and
compare that with the request volume. High cumulative time alone does
not prove a slow individual request.

```promql
topk(5, sum by (handler) (increase(grafana_http_request_duration_seconds_sum[15m])))
sum by (handler) (increase(grafana_http_request_duration_seconds_count[15m]))
```

## Service reliability

Open [Service reliability](https://grafana.localhost:8443/d/project2027-slo)
under **Dashboards → Project2027**. Choose Grafana or Prometheus in
**Traefik backend**. Read the measurement status and HTTP coverage first.
The dashboard time picker changes the plotted history. Each point still
uses its own rolling window. A blank stat or line gap means **insufficient
data**. The two objectives qualify independently.

An **SLI** measures observed service behaviour. An **SLO** sets a target
for that indicator over a period. These are internal learning targets.
The **error budget** is the permitted share of bad events.

| Rolling 24h objective | Eligible requests | Good requests | Minimum volume |
| --- | --- | --- | --- |
| Availability ≥ 99.9% | 2xx, 3xx and 5xx | 2xx and 3xx | 1,000 |
| Latency ≥ 99% within 5s | 2xx and 3xx | Duration ≤ 5s | 100 |

Each minimum allows at least one bad event at the target. It does not
guarantee statistical precision. A quick 5xx fails availability without
improving latency. Exclude 1xx, 4xx (including 401, 404 and 499), code
0 and unknown codes. Check them separately during an incident. A 501
counts as a server failure even if a client requested an unsupported
feature. A redirect counts as success even if the eventual login fails.

### Measurement boundary

The existing Traefik PodMonitor scrapes once per 30s. Its service duration
histogram records backend responses by service, method, protocol and code.
The count and HTTP request counter agreed during discovery. The measured
bucket boundaries were 0.1, 0.3, 1.2, 5 and +Inf seconds. All observed
successful Grafana and Prometheus increments fit within 5s, while some
Grafana requests exceeded 1.2s. Use the exact 5s bucket as a conservative
starting point and revisit after representative continuous use.

These services include operator and automated API traffic. Internal
Grafana-to-Prometheus calls bypass the ingress. DNS, TLS, middleware
rejections, failures before backend selection and errors inside HTTP 200
responses can be invisible. A successful scrape only proves the metrics
endpoint responded. Quiet Nginx and low-volume Alertmanager are excluded.
Existing upstream rules do not measure these backend objectives.

Prometheus retains blocks for 3d or 3GB, whichever comes first. On
1 January 2027 it held about 38h of history, yet the initial 24h check
found only 435 of 2,880 expected Traefik scrapes, one failed. A gap from
19:38:47 to 19:56:52 UTC on 31 December illustrates the problem. Laptop
sleep, a stopped VM or scrape failures can cause gaps. Scrape timestamps
alone cannot identify the cause. No daily verdict was possible. Retention
does not support a 30-day objective.

### Read the recording rules

The [SLO rule group](../../observability/prometheus/resources/slo.yaml)
runs every minute. In [Prometheus](https://prometheus.localhost:8443/graph)
run each line separately. Compare active targets with sample counts, then
check the estimated volume and the qualified results for each service.

```promql
count(up{job="monitoring/traefik"})
sum_over_time(up{job="monitoring/traefik"}[24h])
service_window:slo_coverage:ratio{window="24h"}
service_window_slo:eligible:increase{window="24h"}
service_window_code:slo_responses:increase{window="24h",code=~"5.."}
service_slo:success:ratio24h
service_window_slo:burn:ratio{window="24h"}
service_slo:remaining:ratio24h
service_window_slo:burn:ratio{window=~"5m|1h"}
```

Expect one target. Graph `count_over_time(up{job="monitoring/traefik"}[5m])`
over a day. Ten samples per five minutes are expected. Dips or gaps
indicate incomplete collection. The coverage stat shows the longest
eligible HTTP counter's sample count divided by expected samples.
The complete-window check also requires one Traefik target identity and
2,880, 120 or 10 successful scrapes for 24h, 1h or 5m respectively.
A rollout changing target identity can temporarily suppress the result.
Check unique scrape URLs and the pinned job before changing this guard.

The rules use [increase](https://prometheus.io/docs/prometheus/latest/querying/functions/#increase)
on each raw counter before summing, so resets are handled per series.
For example, inspect eligible responses directly with the following query.

```promql
sum by (service) (
  increase(traefik_service_request_duration_seconds_count{
    job="monitoring/traefik",code=~"[235]..",
    service=~"monitoring-(lab-prometheus-9090|monitoring-grafana-80)@kubernetes"
  }[24h])
)
```

Estimates can be fractional. Initial events before the first sample and
changes during gaps may be missed. A series with only one sample or a
disappeared status series invalidates the window. Latency also requires
matching successful count and bucket sample totals. Subtract the
`le="5.0"` bucket increase from successful volume to count slow responses.
Partial observed volume is diagnostic only. Zero traffic, missing input
or a failed volume gate yields no SLI. Never fill a missing SLI with 100%.

### Budgets and burn alerts

For an objective T with N eligible requests and B bad requests, success
is `1 − B/N`, allowed bad events are `N × (1 − T)`, and consumption is
`B / (N × (1 − T))`. Remaining budget is one minus consumption. Keep
negative values to show overspend. For 10,000 eligible requests and 3
server errors, availability is 99.97%, 3 of 10 allowed events are spent,
and 70% remains. The latency allowance uses its own successful denominator.
A time-based budget at 99.9% would allow 86.4 seconds per day. Request
budgets weight busy periods more heavily and cannot be converted to downtime.

Burn is the window's bad fraction divided by the permitted fraction.
At 1× the service is consuming budget at the target rate. For steady
traffic 6× for one hour spends 6/24 or 25% of a daily budget.
For variable traffic check actual event consumption. Both alerts require
a qualified day, ≥100 events in 1h and the existing platform routes.

- **ServiceBudgetFastBurn** is critical after 2m above 6× in both 1h and
  5m, with ≥20 events in 5m and ≥3 estimated bad events in 1h.
- **ServiceBudgetExhausted** warns after 10m with daily burn ≥1× and
  hourly burn >1×. A firing critical alert suppresses this warning for
  the same service and objective. The budget can remain spent after
  the hourly condition clears. Check the remaining stat before closing.

Short-window burn can appear while the daily verdict is unknown. Keep
using [platform alerts](#alerting) during gaps. Slack and email remain
disabled. No release gate or automatic rollback is attached.

### Investigate and recover

1. Run `make monitoring-status`, `make monitoring-alerts` and the
   [target checks](#start-with-coverage). Inspect the last evaluation
   of `project2027.reliability` in [Rules](https://prometheus.localhost:8443/rules).
   Expect health OK. For gaps check VM uptime, discovered targets,
   series labels and traffic. Allow a full clean window to accumulate.
2. Select each backend. Compare the 24h volume and budget with the
   queries above. Inspect codes, ready endpoints, backend logs and recent
   rollouts. Use the [overview](https://grafana.localhost:8443/d/project2027-platform)
   to correlate saturation and latency. Investigate an unknown result
   before relying on it for release decisions.
3. With healthy signals and budget available, proceed with normal reviewed
   releases. Investigate accelerating burn. At exhaustion defer discretionary
   changes, prioritise reliability fixes and review recovery with the owner.
   Revert a confirmed regression via a checked PR. Watch hourly burn fall,
   verify alerts clear and track the rolling budget as old failures age out.
4. For a rule or panel change run `make validate-monitoring`, then
   `make validate`. The [offline fixtures](../../tests/monitoring/slo.yaml)
   exercise both services without generating traffic. Expect both rule suites
   to pass. After CI and merge check the monitoring Git revision, rule health
   and [dashboard provisioning](#provision-verify-and-recover). For rollback
   restore the last working rules and JSON in place. Pruning is disabled.
   To retire the initial group, first neutralise its rules in a reviewed
   revision and plan explicit removal separately. Preserve monitoring data.

## Alerting

Prometheus 3.17.0 evaluates platform rules every 30s and [SLO rules](#service-reliability) every minute. A matching label set enters
**pending**, then **firing** if it remains true for the rule's `for` period.
When it clears, the alert resolves. Prometheus discovers the internal
`monitoring/lab-alertmanager` Service endpoints and sends firing alerts and
resolutions to API v2. Alertmanager 0.35.1 groups, deduplicates, inhibits,
silences and routes them. A silence affects delivery only. A rule evaluation
error or lost metric can hide a failure, so check coverage before declaring recovery.

Open [Prometheus alerts](https://prometheus.localhost:8443/alerts) and
[Alertmanager](https://alertmanager.localhost:8443/) with the existing
[private access](#private-access). Run `make monitoring-alerts` for a
credential-free summary of both views. Pending alerts appear only in
Prometheus. Expect Watchdog firing continuously on the heartbeat receiver.
Watchdog proves the local path up to Alertmanager. An independent external
watcher would be needed to report total lab failure.

### Coverage and thresholds

The chart supplies 134 alerts. Inspect [loaded rules](https://prometheus.localhost:8443/rules)
for exact expressions and current evaluation errors. Important examples include:

| Signal | Upstream behaviour |
| --- | --- |
| Nodes | KubeNodeNotReady checks schedulable nodes for 15m. CPU and memory above 90% for 15m produce info and warning respectively. Filesystem space and inode rules check depletion. |
| Pods and replicas | KubePodCrashLooping, KubePodNotReady, KubeDeploymentReplicasMismatch and KubeStatefulSetReplicasMismatch guard sustained failures. CPUThrottlingHigh is informational after 15m above 25% throttled periods. |
| Storage | KubePersistentVolumeFillingUp checks projected exhaustion and critically low free space. Local-path reports the [shared filesystem](#local-volumes). Monitor TSDB compaction, reloads and ingestion separately. |
| Collection and delivery | TargetDown checks over 10% of a discovered group down for 10m. PrometheusRuleFailures and PrometheusMissingRuleEvaluations cover evaluation. Reload, discovery, queue and notification failure rules cover the path to and from Alertmanager. Notification counters need a configured integration. |

The six [platform rules](../../observability/prometheus/resources/alerts.yaml)
use the existing `release: monitoring` selector. Thresholds are starting
points for this small lab, not service-level commitments.

| Rule | Condition and response |
| --- | --- |
| ContainerRecentlyOOMKilled | Last termination was OOMKilled for the same pod UID and container, less than 10m ago, for 1m. Check previous logs, limits and node pressure. A later termination can replace this evidence. |
| PrometheusMemoryPressure | Working set above 85% of a positive limit for 10m. Compare head series and query load before resizing. The observed six-hour peak was about 292Mi of 1536Mi. |
| ArgoCDApplicationNotReady | Degraded, missing or unknown health, unknown sync, drift, or failed/error phase for 10m. Stable application labels tolerate normal rollout transitions. Review the operation and diff. |
| PlatformTelemetryMissing | Five minutes without a selected exporter job or any Argo CD application series. Check PodMonitor and ServiceMonitor discovery. Compare individual replica counts with `make monitoring-targets`. |
| TraefikBackendHighErrorRate | Critical if over 10% of requests return 5xx. Split by code and backend and check ready endpoints. |
| TraefikBackendSlowRequests | Warning if over 10% exceed the measured five-second histogram bucket. Inspect resource pressure and upstream response time. |

Both HTTP rules require at least 100 estimated requests per service over
10m and five continuous minutes of impact. This avoids paging for a few
slow requests or an idle service. Counters are evaluated before aggregation.
The volume gate depends on unique scrapes. Investigate duplicate URLs or
missing jobs before trusting it. Low-volume outages can escape these rules.

### Grouping and suppression

[Routing](../../observability/prometheus/alertmanager.yaml) groups by alert
name, severity, namespace, job, application name and service. Different
instances of the same incident can share a group. Alertmanager deduplicates
repeated updates for the same label set. Avoid changing labels with every
measurement. Put changing details in annotations.

- **Critical** means investigate immediately. Wait 10s for related alerts,
  then repeat after 1h. **Warning** means investigate sustained degradation.
  Wait 30s and repeat after 4h. Changes to a group wait up to 5m.
- `namespace=platform-lab` selects the workload receivers. Platform
  receivers handle other namespaces, GitOps, ingress and cluster alerts.
  **Info** and unclassified signals stay on local-info. Watchdog has its
  own 12h repeat. None of these receivers sends messages today.
- InfoInhibitor suppresses info delivery only in the same nonempty
  namespace while the upstream signal fires. Critical Traefik errors
  inhibit the slow-request warning only for that same nonempty service.
  Neither rule removes alert evidence or suppresses Watchdog.

For maintenance, open the exact alert in Alertmanager, choose **Silence**,
and match alertname plus the affected namespace and resource (pod, service
or instance as applicable). Preview the matches. Set an owner, reason and
short end time, for example 15m. Confirm only intended alerts show a silence
in `make monitoring-alerts`. Expire it early under **Silences** when done.
Verify suppression clears or the alert resolves. Never silence an entire
severity or the heartbeat. This replica has ephemeral silence history.

### Investigate an alert

1. Run `make monitoring-status` and `make monitoring-alerts`. Locate the
   alert labels, start time, rule and annotations. Review the same window in
   the [overview](https://grafana.localhost:8443/d/project2027-platform).
2. Check `make monitoring-targets` for missing endpoints and Alertmanager
   readiness. The final Grafana login check is independent. In Prometheus,
   `prometheus_notifications_alertmanagers_discovered` should show one
   endpoint. Inspect `increase(prometheus_notifications_errors_total[10m])`
   for delivery errors. No series can mean no errors recorded.
3. Use the [shell helpers](#first-installation) and run
   `m get prometheusrule,alertmanager,alertmanagerconfig`,
   `m get events --sort-by=.lastTimestamp` and `a get applications`.
   Expect the project rule, a Ready Alertmanager, no AlertmanagerConfig
   and Synced/Healthy applications. Check `make monitoring-resources`
   for actual pressure. Compare Git with the last known healthy revision.
4. For missing routes check `alertmanager_config_last_reload_successful`
   equals 1. Inspect receiver matches, group timers, inhibition and
   silences. Credential or TLS failures need a protected review. Never
   print the generated Secret. Recheck the original signal after recovery.

### Change routing safely

The [ownership decision](../decisions/0004-local-gitops.md#monitoring-ownership)
keeps the existing native Secret mechanism. The policy applies globally,
including to alerts without a namespace. No AlertmanagerConfig is deployed.
By default, selected AlertmanagerConfig fragments match alerts in their
own namespace. A fragment in monitoring alone would miss other namespaces.

1. Change the policy on a feature branch. From the repository root run
   `shasum -a 256 observability/prometheus/alertmanager.yaml`. Set
   `alertmanager.alertmanagerSpec.configSecret` in the [values](../../observability/prometheus/values.yaml)
   to `alertmanager-routes-` followed by the first 16 hex digits.
2. Run `make validate-monitoring`, then `make validate`. CI checks the
   digest, rendered CRDs and selectors, tests normal, pending, firing
   and resolved states with the [fixtures](../../tests/monitoring/alerts.yaml)
   and checks all receiver matches with the pinned amtool. Tool downloads
   use SHA-256 verification and temporary directories.
3. **Before merging routing changes**, including the first upgrade from
   discard, run `make monitoring-init` from the reviewed feature checkout
   on the dedicated lab. Expect existing credentials retained and the
   named immutable Secret verified. Never merge a reference to a missing
   Secret. Fresh installs already stage this during bootstrap.
4. After both required checks pass, merge through a PR. Argo CD selects
   the Secret and delivers the rule. The Operator reconciles its generated
   configuration. Verify Watchdog, both Application states and reload
   success. A rules-only change needs no Secret staging.
5. For rollback, verify the old Secret exists by name via
   `m get secret NAME -o name`, then revert the policy and reference in
   the same reviewed PR. The original fallback is
   `alertmanager-lab-alertmanager`. For bad rules restore known-good
   expressions in place. With pruning off, simply removing a manifest
   leaves the live rule behind. Validate and confirm recovery again.

### Slack and email placeholders

No external receiver is active. Plan Slack for warnings and critical
alerts, plus email for critical alerts. Require approved destinations
before enabling either or sending tests. Use a private Slack webhook
bound to the approved channel and authenticated SMTP with TLS.
Keep the following settings inactive until a reviewed integration:

| Integration | Future receiver settings |
| --- | --- |
| Slack | `slack_configs` with `api_url_file`, approved channel and `send_resolved: true` |
| Email | `email_configs` with approved sender, recipient, SMTP host, `require_tls: true`, `auth_password_file` and `send_resolved: true` |

Use the existing private bootstrap directory and a separate Secret created
from files. Mount via `alertmanagerSpec.secrets` and reference files below
`/etc/alertmanager/secrets/<secret-name>/`. Keep credentials out of routing
YAML. Replace the local-only CI guard with checks for the reviewed receiver
types, file paths and destinations before activation. Verify a labelled
test reaches the intended recipients and resolves, then remove the test.
Do not infer external delivery from the local Alertmanager view.

## Troubleshoot collection

The initial K3s assessment found over 130,000 samples per interval
across the API and kubelet jobs, including overlapping API histograms.
The [filters](../../observability/prometheus/values.yaml) keep API request,
certificate and availability signals on the API job and node agent metrics
on the kubelet job. cAdvisor has separate filters. The API target
intentionally omits `apiserver_request_duration_seconds_bucket`. The
[collection cost queries](#recording-rules-and-collection-cost) show the
reduction in stored samples. Filtering still transfers the full response.
Check new rules against this selection before enabling them. The built-in
Watchdog alert should reach the internal Alertmanager with no external
notifications. Metrics Server continues to supply kubectl top.
Restrict collectors and monitor labels
before adding targets to control the number of time series.

```sh
make monitoring-resources
make monitoring-diagnose
m get pods -o wide
m logs deploy/lab-operator --tail=30
m get servicemonitor,podmonitor --show-labels
m get endpointslices
```

Compare measured pod use with [requests and limits](../../observability/prometheus/values.yaml).
Measure the VM once. The three node views share the kernel, memory and
disk. Check claim directories and VM free space again after 72 hours.
The 3GB chart setting (reported as 3GiB by Prometheus) removes older blocks and does not cap instantaneous disk
usage. WAL and head chunks can grow. local-path sizes are requests, not
filesystem quotas. Alertmanager has no external receivers and keeps
ephemeral state. A replacement can lose silences and notification history.

| Symptom | Investigate and recover |
| --- | --- |
| ComparisonError or Forbidden | Inspect conditions in monitoring-status and the affected resource in monitoring-diagnose. Check both repositories, CRDs and controller RBAC before retrying. |
| Missing job or DOWN | Match monitor release labels, target namespace, selectors, named ports and EndpointSlices. For 403 check the scraper identity. For x509 check the CA and SAN. Restore matching certificates and recheck targets. |
| No StatefulSet or Pending | Review Operator logs, events, storage class, node affinity and free capacity. Inspect a named pod with `m describe pod NAME`. Never delete the claim to reschedule. |
| 404, 401 or 503 | Verify the exact HTTPS hostname, middleware Secret, local credentials and ready backend endpoints respectively. For Grafana check the internal data source URL and NetworkPolicy. |
| OOM or rising disk use | Compare usage with limits and VM headroom. Reduce unnecessary series or retention through review before resizing. |

If the Operator exits with `missing permission on status subresource`,
check its startup permissions even for unused Probes and AlertmanagerConfigs.

```sh
for resource in probes alertmanagerconfigs; do
  m auth can-i update "$resource.monitoring.coreos.com" --subresource=status \
    --as=system:serviceaccount:monitoring:lab-operator
done
k diff -f environments/local/monitoring/access.yaml
```

Both reviews should say yes. Restore the reviewed namespace Role using
the bootstrap access step and let kubelet retry. Expect two Ready
StatefulSets. Warnings about cluster-wide event emission or disabled
PrometheusAgent and Thanos controllers do not require wider privileges.

For route isolation use `make monitoring-forward APP=prometheus` on 19090,
`APP=alertmanager` on 19093 or `APP=grafana` on 13000. Use HTTP on
127.0.0.1 for diagnostics and Ctrl-C to close. These bypass Traefik auth.
Grafana normally requires its HTTPS origin for session cookies.

## Upgrade and recover

1. Save an encrypted backup of the private directory including Grafana's
   encryption key. Record both revisions and PVC/node mappings with
   `make monitoring-status` and `m get pvc -o wide`. Before maintenance
   [back up data outside the VM](k3d.md#backup-and-rebuild) using a consistent
   copy during approved downtime. A retained claim is no backup. local-path
   uses Delete reclaim and node loss may be permanent.
2. Review upstream migration notes, stored CRD versions, image indexes,
   chart hash, Operator RBAC, rules and matching promtool checksums. Run
   `make validate`. For coordinated upgrades pause delivery before merging
   the reviewed change. Check that no operation is active.
   ```sh
   a patch application monitoring --type=merge -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}'
   a get application monitoring -o json | jq '{auto:.spec.syncPolicy.automated,operation:.operation}'
   ```
3. From merged main repeat the CRD review, establishment and access steps
   for changed prerequisites. Review the new Application diff before
   applying the registration file to resume. Routine compatible changes
   to values and resources alone reconcile automatically. Recheck status,
   targets, ingestion and Nginx. Never prune CRDs or remove a namespace.
4. For a failed rollout pause, revert through a checked PR, review version
   compatibility and reapply the last compatible registration. Preserve
   newer CRDs unless a documented safe migration exists. For a rebuild,
   recover private files before initialization. Restore matching data
   from independent backups before allowing writers. Never point an older
   Grafana at an incompatible upgraded database.
5. Check each annual certificate with `openssl x509 -checkend 2592000 -noout -in "$private/monitoring.crt"`
   and repeat for node.crt. Before expiry arrange a reviewed replacement
   with the same SANs, update the corresponding TLS Secret and client trust,
   verify exporter reload and repeat the endpoint tests. Recover missing
   files from backup instead of generating credentials against existing data.

Upgrade, certificate rotation, disaster recovery and destructive procedures
are operational guidance. They are not part of first-install validation.
