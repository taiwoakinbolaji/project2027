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
The eight image indexes in the [stack](../../observability/prometheus/values.yaml)
and [Grafana](../../observability/grafana/values.yaml) values include Linux
ARM64 and AMD64. Validation checks Helm output, strict Kubernetes,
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
```

**Stop before continuing.** Restore the protected local monitoring directory.
Follow [Sealed Secrets](security-basics.md#sealed-secrets) through controller
bootstrap, key recovery, CLI setup and certificate checks. Validate the
committed metrics-auth ciphertext against the restored controller. A new key
or a new password cannot recover the existing login. For an independent lab
follow the resealing procedure before registering monitoring.

```sh
k apply -f environments/local/monitoring/access.yaml
make monitoring-init
m get pvc
make argocd-upgrade
make argocd-status
a apply -f environments/local/projects/monitoring.yaml
```

Before registering monitoring complete [certificate installation](tls.md#installation)
and confirm all four leaves are Ready. The operator's monitoring-tls pair
is retained as rollback material. Traefik consumes the managed leaves.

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
monitoring, one protected SealedSecret, no conflicting owners, plaintext Secrets, RBAC or deletion requests.

```sh
k patch --local -f environments/local/applications/monitoring.yaml --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | a create -f -
a get application monitoring -o json | jq '.status | {sync,conditions,resources}'
```

If the comparison is clean apart from missing new resources, activate the
reviewed policy. A first apply can warn about a missing last-applied annotation.
Argo CD reconciles the verifier before the authentication middleware, then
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
make verify-https
openssl x509 -in "$HOME/.config/project2027/project2027-ca.crt" -noout -dates -fingerprint -sha256
for host in prometheus grafana alertmanager; do
  dscacheutil -q host -a name "$host.localhost"
  curl -q --noproxy '*' --cacert "$HOME/.config/project2027/project2027-ca.crt" -sS -o /dev/null \
    -w "$host %{http_code}\n" "https://$host.localhost:8443/"
done
```

Expect loopback, two 401s and Grafana redirecting to login. Use [scoped client trust](tls.md#trust-boundaries) after fingerprint verification.
Keep TLS verification enabled. On a private Mac with clipboard sharing
disabled, copy one password at a time and clear the clipboard after pasting.

```sh
pbcopy < "$private/metrics"    # observer for Prometheus and Alertmanager
pbcopy < /dev/null
pbcopy < "$HOME/.config/project2027/monitoring/grafana"    # admin at bootstrap or after a synchronised reset
pbcopy < /dev/null
```

Grafana stores login changes in SQLite on `grafana-data`. The Kubernetes
Secret and local bootstrap file can still agree after you change your
password. Use your current password for the browser. Initialization
preserves the existing database and cannot reset that login.

Run [`make credentials-status`](security-basics.md#verify-operator-credentials)
to compare the local login, live admin identity, Secret and certificate pairs.
Run `make monitoring-targets` to verify scrape targets and Grafana data sources. For a Grafana
401 after successful Alertmanager readiness, follow the recovery steps below.

### Recover Grafana access

The Grafana password file feeds the private netrc used by
`make monitoring-targets`. Changing the password only in the browser
leaves the CLI and bootstrap Secret behind. Use the recovery command for
an **approved** reset of this lab’s original admin (user ID 1). This
replaces the existing password. You may need to sign in again.

First confirm that the API, database and original claim are healthy.
Reuse the functions from [first installation](#first-installation).

```sh
make status
m get deploy monitoring-grafana
m get pvc grafana-data
curl -q --noproxy '*' --cacert "$HOME/.config/project2027/project2027-ca.crt" -fsS \
  https://grafana.localhost:8443/api/health | jq -e '.database=="ok"'
```

Expect one Ready replica, the original Bound claim and true. Check TLS,
routing and backend failures before resetting anything. Keep an encrypted
backup of the private directory, including the original encryption key.
Run from the repository root with shell tracing off.

```sh
make monitoring-reset-grafana CONFIRM=project2027
make monitoring-targets
```

The script generates a random password in a private staging directory,
dry-runs a single-key Secret patch and sends the password to the
[Grafana CLI](https://grafana.com/docs/grafana/latest/administration/cli/)
over stdin. It verifies the new administrator login against the running
database, patches only `admin-password` and updates the two private files.
No redeploy or database deletion is needed. The running pod may retain its
original bootstrap environment until replacement. SQLite is authoritative.

Expect the verified login message, healthy targets, Alertmanager discovery
and readiness, then Grafana reporting OK for Prometheus and, once logging
is registered, Loki. Check Tempo after registering tracing. Use [private access](#private-access) to copy the
synchronised password for the browser. Refresh the [encrypted operator backup](security-basics.md#protect-the-operator-files).

If interrupted, keep `$private/.grafana-reset` private and intact. Fix the
reported cause and rerun the confirmed command to finish with the same
password. Never restore just an old password file against a changed
database. For an unexpected user, key, custom netrc or claim, stop and
reconcile with the original lab backup. For a 403 check permissions.
For a data source failure after successful authentication, verify the
[proxy health](#inspect-the-data-path-and-queries) and Service endpoints.
Never paste a password into a command argument, ticket or Git.

### Metrics access

The [strict metrics-auth SealedSecret](../../observability/prometheus/resources/metrics-auth.yaml)
contains the bcrypt verifier. Keep the password and client files private.
See [adoption and rollback](security-basics.md#adopting-metrics-authentication).

Traefik BasicAuth protects Prometheus and Alertmanager. The name observer grants no special
read-only role. Treat Alertmanager access as sensitive because a user can
silence alerts. Prometheus admin API is off. [NetworkPolicy](security-basics.md#platform-network-isolation) isolates
ingress by default. Only explicit workload and port pairs admit UI,
query, scrape and notification traffic. [Grafana egress](security-basics.md#verify-grafana-egress)
permits cluster DNS and the three configured data sources. Review the
network contract before adding a plugin or another remote endpoint. Internal traffic uses Services and EndpointSlices.
Node Exporter runs with host networking and read-only host mounts for the
K3d Linux node root, /proc and /sys. It needs neither privileged mode nor
host PID access. A TLS proxy on 9100 authenticates projected tokens and
checks Kubernetes authorization before forwarding to loopback.
The proxy uses a read-only root. Review the [node exceptions](security-basics.md#container-and-filesystem-review)
and [rollout checks](security-basics.md#rollout-and-rollback) before
upgrading or applying namespace policy. Baseline would block replacements.

## Grafana dashboards

Sign in through [private access](#private-access). Open
[Project2027 · Platform overview](https://grafana.localhost:8443/d/project2027-platform)
under **Dashboards → Project2027**. Start with all filters, the last hour
and one-minute refresh. Expect 26 panels across six sections. A new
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
5. Compare **Logs · delivery rate** with **Alloy · lost entries and retries**.
   A successful retry can raise the batch count without losing entries.
   Batching and scrape timing shift the curves. Compare the shared filesystem
   panel with [actual directory sizes](#local-volumes). These panels ignore
   namespace filters. Check Tempo separately with `make tracing-status`.
6. Use **RED** for services. Check request **rate**, server **errors**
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
If the CLI returns 401 but this succeeds, check [Grafana recovery](#recover-grafana-access).
Keep passwords out of Git and command arguments.

To see the exact queries, units and legends from the
[overview JSON](../../observability/grafana/dashboards/platform.json)
run this from the repository root.

```sh
jq -r '.panels[] | .title as $title | .targets[]? |
  [$title, .legendFormat, .expr] | @tsv' observability/grafana/dashboards/platform.json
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

Edit [Grafana values](../../observability/grafana/values.yaml) for image,
resources, login settings, data sources, correlation links and file providers.
Keep the top-level `grafana:` key. Helm passes its contents to the bundled
subchart. `make validate-monitoring` rejects Grafana overrides in the stack
file and unrelated top-level keys in the Grafana file.

The pinned chart emits 24 dashboard ConfigMaps. Its default discovery
sidecar is disabled. Grafana mounts seven selected maps in one directory.
The [monitoring Kustomization](../../observability/prometheus/resources/kustomization.yaml)
includes the [Grafana Kustomization](../../observability/grafana/kustomization.yaml).
It packages [platform.json](../../observability/grafana/dashboards/platform.json)
and [slo.json](../../observability/grafana/dashboards/slo.json) under the
stable name `project2027-grafana`.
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

Compare discovered and successful scrapes by job. With cert-manager and [Sealed Secrets](security-basics.md#sealed-secrets), expect 25 targets in 12 jobs
before [logging](#centralised-logging), 29 in 14 jobs after logging, 30 in 15 jobs with Tempo
and 32 in 16 jobs after [security events](security-events.md). The third expression lists failed targets. The fourth flags
repeated job, instance and path combinations for inspection. If an entire job
disappears it has no series to compare with zero. The fifth returns
1 only if the Traefik series is missing. Check monitor selectors, ports
and EndpointSlices with `make monitoring-diagnose` before blaming the app.
The last two check coverage for series present in each window.
At 30 seconds expect about 10 and 30 samples respectively. A scrape failure
still records an up sample. Gaps after sleep or a restart can distort rates.

There are eight ServiceMonitors and eight [PodMonitors](../../observability/prometheus/resources/targets.yaml).
The six kubelet targets are three nodes times two paths, /metrics and
/metrics/cadvisor. Use `make monitoring-targets` to check unique URLs,
including separate reloader ports. Each node must provide both kubelet
paths. Once either logging Application is registered, require one Loki
target and one Alloy target per node. During initial bootstrap wait until
both are running before checking the complete inventory. For authentication
failures see [Grafana recovery](#recover-grafana-access).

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
kube_persistentvolumeclaim_resource_requests_storage_bytes{namespace=~"monitoring|logging"} / 1024^3
kubelet_volume_stats_capacity_bytes{namespace=~"monitoring|logging"} / 1024^3
100 * kubelet_volume_stats_used_bytes{namespace=~"monitoring|logging"} / kubelet_volume_stats_capacity_bytes{namespace=~"monitoring|logging"}
```

Compare the requested GiB with reported capacity and filesystem used %.
The local-path claims share the approximately 98 GiB VM filesystem despite
1 GiB and 5 GiB requests. These local-path metrics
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
recording rules. With seven platform and two budget alerts, expect 73
recording and 143 alerting rules in total. If repeated queries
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

Use the [incident process](#incident-response) to track impact, ownership and recovery.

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

The seven [platform rules](../../observability/prometheus/resources/alerts.yaml)
use the existing `release: monitoring` selector. Thresholds are starting
points for this small lab, not service-level commitments.

| Rule | Condition and response |
| --- | --- |
| ContainerRecentlyOOMKilled | Last termination was OOMKilled for the same pod UID and container, less than 10m ago, for 1m. Check previous logs, limits and node pressure. A later termination can replace this evidence. |
| PrometheusMemoryPressure | Working set above 85% of a positive limit for 10m. Compare head series and query load before resizing. The observed six-hour peak was about 292Mi of 1536Mi. |
| ArgoCDApplicationNotReady | Degraded, missing or unknown health, unknown sync, drift, or failed/error phase for 10m. Stable application labels tolerate normal rollout transitions. Review the operation and diff. |
| PlatformTelemetryMissing | Five minutes without a selected exporter job or any Argo CD application series. Check PodMonitor and ServiceMonitor discovery. Compare individual replica counts with `make monitoring-targets`. |
| SealedSecretReconciliationFailed | A Synced condition has been false or unknown for five minutes. Follow [safe diagnostics](security-basics.md#sealed-secrets) before retrying. |
| AlloyLogDeliveryLoss | Warning if Alloy writer drops increased over 10m and the condition lasts 2m. A single loss can keep the rolling condition true. Inspect [log delivery](#query-and-diagnose-logs), rejections and disk. Excludes intentional processing drops. An absent writer series requires separate discovery checks. |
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

For ProjectBackupFailed, ProjectBackupOverdue or ProjectRestoreTestOverdue,
use the [host recovery checks](disaster-recovery.md#diagnosis). Node-exporter
reads the dedicated textfile directory from its existing read-only mount.
Run `make backup-status` to refresh after starting the lab. The Recovery row
in Platform overview covers the last observed host state.

1. Run `make monitoring-status` and `make monitoring-alerts`. Locate the
   alert labels, start time, rule and annotations. Review the same window in
   the [overview](https://grafana.localhost:8443/d/project2027-platform).
2. Check `make monitoring-targets` for missing endpoints and Alertmanager
   readiness. The Grafana data source checks use separate credentials. In Prometheus,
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

Compare measured pod use with the [stack](../../observability/prometheus/values.yaml)
and [Grafana](../../observability/grafana/values.yaml) resource budgets.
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
    --as=system:serviceaccount:monitoring:lab-operator \
    --as-group=system:authenticated --as-group=system:serviceaccounts --as-group=system:serviceaccounts:monitoring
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

## Incident response

Use UTC throughout. The following checks are read-only on the dedicated
cluster. Run from the repo root, with the [shell functions](#first-installation)
defined. The failure paths below are investigation procedures. Do not induce
failures or use the disruptive workload exercises during triage.

1. **Detect and scope.** Record the first symptom, affected users, namespace,
   route, time and last healthy revision. Treat widespread unavailability
   or data loss as critical, partial degradation or a blind telemetry path
   as urgent, and isolated historical warnings as review items. Assign an
   owner. Validate a real request before attributing service impact to an
   alert. [Check routing](#investigate-an-alert) and alert freshness.
2. **Locate the failing boundary.** Start outside Kubernetes. An unreachable
   API needs the [engine checks](k3d.md#verify-the-engine) before in-cluster
   diagnostics. Run these separately so one failure cannot hide another.

```sh
kubectl --kubeconfig="$HOME/.kube/project2027.yaml" config current-context
make status
make monitoring-status
make monitoring-diagnose
make monitoring-alerts
make monitoring-targets
make logging-status
make tracing-status
a get applications
git log -5 --oneline
```

Expect `k3d-project2027`, healthy API, three Ready nodes and available
controllers. Compare cluster warning timestamps and restart evidence with
current readiness. A container's last exit survives recovery. Events expire.
Check the actual GitOps revision against protected main, not just local HEAD.
Verify [coverage](#start-with-coverage), [log delivery](#query-and-diagnose-logs)
and [real trace retrieval](#verify-tracing) independently. A missing Tempo
registration warns during target checks and fails the trace check. A Grafana
data source definition alone cannot serve traces.

3. **Build a timeline.** Use the [dashboard sequence](#follow-a-symptom)
   for RED and USE. The four golden signals are latency, traffic, errors
   and saturation. Compare a healthy and affected interval. Filter Loki by
   namespace and container, then by pod and timestamp. For a structured
   trace ID, verify the same ID and parent chain in Tempo. Without an ID
   report a time correlation only. Check [SLO eligibility and coverage](#service-reliability)
   before quoting budget impact. Preserve sanitised evidence before retention
   or rotation removes it.
4. **Test one hypothesis at a time.** Select an affected pod and its actual
   container from the output. Example for the existing Nginx Deployment
   (use a failing replica when relevant). Review log output privately.

```sh
ns=platform-lab
k -n "$ns" get pods -o wide
pod=$(k -n "$ns" get pods -l app.kubernetes.io/name=nginx -o jsonpath='{.items[0].metadata.name}')
k -n "$ns" describe pod "$pod"
k -n "$ns" get events --field-selector "involvedObject.name=$pod" --sort-by=.lastTimestamp
k -n "$ns" logs "$pod" -c nginx --since=15m --tail=50
k -n "$ns" logs "$pod" -c nginx --previous --tail=50
k -n "$ns" get svc,ingress,networkpolicy
k -n "$ns" get endpointslices -l kubernetes.io/service-name=nginx
k -n kube-system get endpointslices -l kubernetes.io/service-name=kube-dns
```

Expect a scheduled Ready pod, successful probes, two ready Nginx backends
and a CoreDNS endpoint. Previous logs require a previous container. Skip
that command for a first start. Never attach raw logs, environment or
sensitive annotations to an incident.

| Symptom | Discriminating evidence and recovery |
| --- | --- |
| Pending or missing pod | `FailedScheduling` identifies resource, taint or affinity mismatch. Compare `k describe nodes`, requests and [placement rules](workload-basics.md#diagnose-missing-replicas). With no pod, check ReplicaSet FailedCreate events and [quota](workload-basics.md#inspect-the-budget). Revert the offending request or constraint. |
| ImagePullBackOff | Inspect the earliest pull event for missing digest, ARM64 platform, DNS or registry denial. Verify the pinned image and access privately. Restore a known-good digest. |
| CrashLoopBackOff or probe failure | Check exit, previous logs, command and mounted config. Readiness removes a backend from ready endpoints. Startup and liveness failures can restart a container. Compare port, path, timeouts and cold-start latency before adjusting probes. |
| OOMKilled or eviction | Compare last reason and time with limits, working set, node conditions and `Evicted` events. Exit 137 alone is inconclusive. Separate cgroup exhaustion from MemoryPressure or DiskPressure. Stop growth via an approved rollback and verify stable usage. |
| CPU throttling | Compare [throttled periods](#review-resource-efficiency), CPU limit, VM contention, scrape or request latency and reload success. Investigate retries and bursts before raising limits. |
| NodeNotReady or pressure | Check node conditions, `k -n kube-node-lease get leases`, Docker stats and [control plane](k3d.md#investigate-the-control-plane-and-network). Several simultaneous failures may share one VM. Preserve storage and investigate host pressure before any approved recovery. |
| Pending PVC or full disk | `k get pvc -A` and `m describe pvc grafana-data` show binding and events. Check consumer placement with WaitForFirstConsumer, PV affinity, free bytes and inodes. See [storage troubleshooting](storage-basics.md#troubleshooting). Protect backups, limit growth and never erase WAL or claims. |
| Service or DNS failure | Compare selectors, ready addresses, protocol, targetPort and both policy directions. Compare a known-good client's FQDN and ClusterIP results. Inspect CoreDNS readiness, DNS policy and [forwarding](k3d.md#dns-forwarding-warning) before changing DNS. Node resolution differs from pod DNS. |
| TLS or ingress error | Use [trusted local checks](#private-access) and the [actual Host route](workload-basics.md#verify-the-route-from-macos). Check clock, SAN, CA and certificate dates. An unmatched host can return 404. Investigate refused upstream connections or protocol mismatch for 502, absent ready endpoints for 503, and latency, policy or upstream timeouts for 504. Confirm the response origin before blaming Traefik. |
| Argo CD OutOfSync or Degraded | The first indicates a desired/live difference, the second failed resource health. Inspect revisions, conditions and rollout events, including `make argocd-diagnose` for Nginx. Restore the reviewed source or missing prerequisite. Follow [GitOps recovery](argocd.md#ownership-and-recovery). |

5. **Mitigate and verify.** Identify the last healthy SHA and review
   `git diff <healthy-SHA>..<affected-SHA> -- <affected-path>`. With approval
   revert the responsible change on a branch through CI and PR. Restore
   operator-owned prerequisites separately. A revert cannot recover lost
   data. Never force sync, prune or recreate a claim as first aid. Repeat
   the original request, check the deployed revision, watch readiness and
   counter increases through the alert window, and verify fresh telemetry,
   route recovery and SLO coverage before closing.

### Incident and postmortem template

Use one copy per incident in a private incident record.

- Owner, severity, scope, detection source and affected revision
- UTC start, detection, acknowledgement, mitigation and verified restoration
- User impact, failed/eligible operations, SLO window, coverage and budget impact
- Evidence timeline, competing hypotheses, confirmed cause, contributing factors and unknowns
- Mitigation, rollback boundary, recovery evidence and residual risk
- Prevention, detection gaps, action owner, due date and verification method

For one incident report detection delay (detection minus onset), acknowledgement
delay (acknowledgement minus detection) and restoration time (restoration minus
onset). Average comparable incidents for MTTD, MTTA and MTTR respectively.
Use unknown for missing timestamps.

## Capacity planning

### Collect a baseline

Use the [dedicated context](#first-installation). Record UTC, uptime,
revision and workload mix. On macOS run the following in order.

```sh
date -u
sysctl hw.memsize hw.logicalcpu vm.swapusage
top -l 2 -n 0 -s 1 | grep -E 'CPU usage|PhysMem' | tail -2
memory_pressure -Q
df -h /System/Volumes/Data
colima list | grep project2027
colima ssh --profile project2027 -- sh -c 'free -m; df -h /var/lib/docker; df -i /var/lib/docker; head -1 /proc/stat; sleep 5; head -1 /proc/stat'
docker --context colima-project2027 stats --no-stream
docker --context colima-project2027 system df
docker --context colima-project2027 top k3d-project2027-server-0 -eo pid,comm,pcpu,rss | grep k3s
k top nodes
k top pods -A --containers
k describe nodes
k get quota -A
make monitoring-resources
```

Host memory includes compressed pages and cache. Check changes in `vm_stat`
swapins and swapouts during a representative session. Swap occupancy alone
cannot prove current thrashing. For the VM CPU busy fraction, subtract the
two idle and iowait deltas from the sum of the first eight counter deltas
after `cpu`, then divide by that sum. Docker reports 100% per core. K3s
RSS is in KiB and process CPU is a lifetime average. Its server combines
control plane and agent work. Do not add processes, pods, containers and
the VM together. They are overlapping measurements at different times.

### Local snapshot

1 January 2027, 19:24–19:30 UTC, main `a2861bd`, before the dashboard and
delivery warning update. These are observations on one Mac, not sizing
defaults. Recheck after material traffic or configuration changes.

| Layer | Evidence |
| --- | --- |
| Mac | 12 logical CPUs, 18 GiB reported, 17 GiB used including about 8 GiB compressed. CPU busy 30–56% in two short samples. About 31 GiB swap occupied with activity. Data volume 726 GiB used, 145 GiB available. |
| Dedicated VM | 4 vCPU, 8 GiB, 100 GiB allocation. About 14% CPU busy over five seconds. 3,515 MiB used and 4,406 MiB available of 7,922 MiB usable. No guest swap. Filesystem 11 GiB used, 83 GiB free. |
| Docker | Server 10.3% CPU / 2.35 GiB, agents 11.9% / 1.56 GiB and 11.5% / 823 MiB, load balancer 0.01% / 8 MiB. Local volumes 10.3 GB. K3s server process about 1.46 GiB RSS. |
| Scheduler | Server and both agents Ready without pressure or taints. Each reports 4 CPUs and 7,922 MiB on the **same** VM. Requests on agent 0, agent 1 and server respectively were 495m / 1,086 MiB, 350m / 566 MiB and 315m / 712 MiB. No pending pods or active placement failures observed. |
| Local-path | Grafana 56 MiB, Prometheus 276 MiB, Loki 676 KiB. Three Bound claims. No Tempo claim. [Capacity readings](#local-volumes) repeat the backing filesystem. |

Running container totals from Pod specs and Metrics Server, CPU m / memory
MiB. Current inventory matched the scheduler's allocated requests. Recheck
init containers, pod overhead, surge replicas, topology and affinity before
planning a rollout.

| Namespace | Requests | Declared limits | Observed |
| --- | ---: | ---: | ---: |
| argocd | 225 / 512 | 1950 / 1792 | 37 / 319 |
| kube-system | 200 / 140 | partial, memory 170 | 20 / 89 |
| logging | 205 / 544 | 1200 / 1536 | 101 / 239 |
| monitoring | 430 / 1104 | 3350 / 3392 | 123 / 657 |
| platform-lab | 100 / 64 | 400 / 128 | 2 / 9 |
| Total before rounding | 1160 / 2364 | 6900 / 7018 | 282 / 1312 |

Traefik, ServiceLB and local-path lacked requests and limits. CoreDNS had
no CPU limit and metrics-server lacked both limits. These K3s-managed
exceptions and system overhead make the declared totals an incomplete
bound. CPU limits already exceed four cores. The 2,840m / 5,558 MiB
difference between VM capacity and requests is **not free capacity**.
Check real memory available, host paging, node fit and quota together.
The lab namespace used two of six pod slots and 100m of its 500m request
budget. Keep a surge slot available. Protect the API, DNS and monitoring
before adding load. Budget the undeployed Tempo separately (75m / 256Mi
request, 500m / 768Mi limit, 5Gi claim) and remeasure with traces enabled.
No evidence supports a larger VM or a sustained additional workload yet.

### Operational evidence

- All 25 running pods were Ready. The operator had four historical restarts,
  including an old permission failure. Its current reconciliation and scrape
  were healthy. Argo CD server and kube-state-metrics each showed a restart
  in the six-hour lookback. Last exits were Completed. Grafana readiness
  warnings around a rollout ended by 19:10 UTC. Its current pod was Ready
  without restarts. Earlier API scrape loss and KubeAPIDown were visible
  around 14:00 UTC. The data do not establish the cause or outage duration.
  No current OOMKilled, evicted, probe-failing or pending workloads were found.
- Prometheus had 37,722 head series, about 985 samples/s and 25 distinct
  healthy scrape URLs at 30s. Largest family `grpc_server_handled_total`
  had 1,940 series. No evidence supports removing it. Worst per-target
  scrape p95 across six hours was 5.18s on Alloy including replaced pods,
  versus 0.38s over ten minutes. Recent evaluation time was below 1% of
  the interval, with no observed rule failures. Query p95 was about 95ms
  on sparse traffic. Watch cardinality, rule cost and latency together.
  Runtime retention reported 3d or 3GiB. Daily SLO coverage was only about
  25%. Defer any compliance verdict.
- Loki saw about 0.56 lines/s and 153 bytes/s over 15m. Ten active streams
  covered four namespaces. The index included `service_name` alongside
  app, cluster, container, namespace, node and stream. No identical
  stream/timestamp/entry tuple in a bounded 1,000-line sample. This cannot
  exclude replay outside the sample. Writer retries and discarded entries
  were zero over 15m. Processing filtered approximately 750 rate-limited
  lines and one sensitive line. Query-range p95 about 0.46s over an hour
  is too sparse to size for production. Eight successful retention passes
  and zero deleted markers on a two-hour-old store leave [expiry pending](#verify-loki-retention).
  Each node had one positions file. Kubelet rotation was 10Mi per file,
  five files. A long collector outage can outlast that buffer.
- Four Applications were Synced and Healthy. The disabled ApplicationSet
  controller's empty endpoint was expected. Merging the tracing files
  provisioned a Grafana UID and PodMonitor, but no Tempo project, Application,
  Service, storage or Traefik override was registered. Three OTLP endpoints
  were advertised with empty queues. The live logging policy still only
  permitted metrics ingress and Loki writes plus namespace DNS. Grafana
  reported failed Tempo DNS resolution. No valid TraceQL, ingestion,
  expiration, exemplars or cross-signal trace validation was possible.
  Complete [tracing bootstrap](#install-tracing) under separate approval.
  Keep missing telemetry distinct from zero throughput.

Reproduce the key measurements in Prometheus. Use the same end time.
Check the target population and number of samples before comparing windows.

```promql
prometheus_tsdb_head_series
sum(rate(prometheus_tsdb_head_samples_appended_total[5m]))
max(prometheus_rule_group_last_duration_seconds / prometheus_rule_group_interval_seconds)
histogram_quantile(0.95, sum by (le) (rate(prometheus_http_request_duration_seconds_bucket{handler=~".*query.*"}[15m])))
max by (job) (quantile_over_time(0.95, scrape_duration_seconds[6h]))
sum by (namespace) (kube_pod_container_resource_requests{resource="cpu"})
sum by (namespace) (kube_pod_container_resource_limits{resource="memory"}) / 1048576
min(kubelet_volume_stats_available_bytes{job="kubelet",namespace=~"monitoring|logging"}) / 1024^3
predict_linear((min(kubelet_volume_stats_available_bytes))[2h:5m], 3600) / 1024^3
```

Use requests or limits and CPU cores or memory bytes as needed. Missing
budgets disappear from sums. The final expression projects shared free GiB
one hour ahead. Use only with continuous sampling, stable mount membership
and a steady trend. Restarts, VM sleep, compaction and short retention make
long forecasts unreliable. Compare repeated directory readings at the same
time of day before extrapolating any store's growth.

### Review resource efficiency

Run `make monitoring-resources` for current use and compare with these
PromQL queries in Explore. Each CPU sample uses the busiest pod per
container name. The second query shows the largest observed working set.
The last shows the fraction of CPU scheduling periods with throttling.

```promql
1000 * quantile_over_time(0.95, (max by(container) (rate(container_cpu_usage_seconds_total{namespace=~"monitoring|logging",container!="",container!="POD",job="kubelet",metrics_path="/metrics/cadvisor"}[2m])))[6h:2m])
max by(container) (max_over_time(container_memory_working_set_bytes{namespace=~"monitoring|logging",container!="",container!="POD",job="kubelet",metrics_path="/metrics/cadvisor"}[6h])) / 1048576
100 * sum by(container) (increase(container_cpu_cfs_throttled_periods_total{namespace=~"monitoring|logging",container!="",job="kubelet",metrics_path="/metrics/cadvisor"}[6h])) / sum by(container) (increase(container_cpu_cfs_periods_total{namespace=~"monitoring|logging",container!="",job="kubelet",metrics_path="/metrics/cadvisor"}[6h]))
```

For the snapshot above, compare the busiest replica of each container at
2m steps. Use `avg_over_time`, `quantile_over_time(0.95, ...)` and
`max_over_time` over that same subquery. For memory use the working set
in MiB instead of CPU rate. Only 546 of about 720 expected 30s Prometheus
samples were present. Logging history was shorter still. Peaks can miss
short bursts.

| Container | CPU mean / p95 / peak (m) | Memory mean / p95 / peak (MiB) | CPU / memory limit |
| --- | ---: | ---: | ---: |
| Prometheus | 47 / 82 / 256 | 281 / 316 / 334 | 1000m / 1536Mi |
| Grafana | 39 / 69 / 194 | 322 / 369 / 456 | 400m / 512Mi |
| Loki | 25 / 39 / 68 | 72 / 83 / 86 | 600m / 768Mi |
| Alloy | 19 / 32 / 47 | 68 / 93 / 111 | 200m / 256Mi |
| Config reloader | 1 / 3 / 21 | 12 / 13 / 14 | 100m / 96Mi |
| Exporter RBAC proxy | 4 / 6 / 48 | 14 / 15 / 15 | 100m / 96Mi |

Reloader and proxy throttling affected 49% and 27% of periods respectively.
That is not CPU time lost. Both reload gauges were 1. The two informational
reloader alerts were inhibited, with no active warning or critical alerts.
Correlate reload failures and exporter latency with throttling before
adjusting limits. Grafana approached 89% of its memory limit. Retain
headroom, avoid reducing its request and measure a representative dashboard
session and upgrades. Preserve existing resource allocations for now.

### Scaling decisions

- **Manual rightsizing** suits this intermittent lab. Compare startup,
  steady state and peak operation over multiple complete windows. Change one
  value via its owner with approval, verify latency, throttling, scheduling
  and SLOs, and revert the PR on regression.
- **[HPA and VPA](https://kubernetes.io/docs/concepts/workloads/autoscaling/)**
  address replica demand and per-pod sizing respectively. Consider HPA
  for sustained parallelisable traffic with reliable requests and spare
  capacity. Start VPA in recommendation mode for variable memory needs.
  Review eviction risk and avoid competing controllers on the same signal.
  Coordinate GitOps ownership of replicas first.
- **[KEDA](https://keda.sh/docs/latest/concepts/)** fits event-driven
  consumers with measurable backlog and an acceptable cold start. No such
  workload or need for an autoscaler was observed.
- **[Node scaling](https://kubernetes.io/docs/concepts/cluster-administration/node-autoscaling/)**
  can expand cloud node groups with Cluster Autoscaler or select suitable
  instances with Karpenter. Neither adds RAM to this Mac. Manually adding
  k3d nodes changes placement and DaemonSet costs inside the same VM.
  It does not create capacity or independent failure domains. Never scale
  a single-copy local storage backend by increasing replicas.

## Move to separate Grafana values

Only for an existing `monitoring` Application with one values file.
Fresh installations use both files from the start. Operators register the
Application itself. Merging its YAML alone leaves the live Application
reading only the stack file, which would lose the Grafana overrides.
The local comparison produced identical output for 80 Helm and 14
Kustomize resources. Verify the live comparison before resuming sync.

Use the [first installation shell functions](#first-installation) and keep
the same shell throughout. Coordinate the merge so main stays stable.
**Before merging**, record the current revision and Grafana identities.
Stop unless the check returns true. Save the printed SHA and UIDs for
rollback. The single values file at that SHA must still include Grafana.

```sh
app=environments/local/applications/monitoring.yaml
git fetch origin main
old=$(git rev-parse origin/main)
echo "$old"
git show "$old:observability/prometheus/values.yaml" | grep '^grafana:'
a get application monitoring -o json | jq -e --arg old "$old" '
  .status.sync.revisions[1]==$old and .status.sync.status=="Synced" and
  .status.health.status=="Healthy" and .operation==null and
  .spec.sources[1].targetRevision=="main" and
  .spec.sources[0].helm.valueFiles==["$values/observability/prometheus/values.yaml"]'
grafana_ids() {
  m get deployment/monitoring-grafana pvc/grafana-data -o custom-columns=NAME:.metadata.name,UID:.metadata.uid
  m get pods -l app.kubernetes.io/name=grafana -o custom-columns=NAME:.metadata.name,UID:.metadata.uid
}
grafana_ids
```

Pause automatic sync and pin the old checkout together. Confirm the output
shows `false`, the saved SHA and no operation. Leave other Applications alone.

```sh
pin_monitoring() {
  git show "$old:$app" | k patch --local -f - --type=json -p "[
    {\"op\":\"replace\",\"path\":\"/spec/syncPolicy/automated/enabled\",\"value\":false},
    {\"op\":\"replace\",\"path\":\"/spec/sources/1/targetRevision\",\"value\":\"$old\"}
  ]" -o yaml | a apply -f -
}
pin_monitoring
a get application monitoring -o json | jq '[.spec.syncPolicy.automated.enabled,.spec.sources[1].targetRevision,.operation]'
```

Merge the reviewed PR after CI passes. From a clean checkout update main,
validate both inputs and preview the new registration with sync still off.

```sh
git switch main
git pull --ff-only origin main
make validate-monitoring
k patch --local -f "$app" --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | a apply -f -
a wait --for=jsonpath='{.status.sync.revisions[1]}'="$(git rev-parse HEAD)" application/monitoring --timeout=5m
a get application monitoring -o json | jq '{
  files:.spec.sources[0].helm.valueFiles,auto:.spec.syncPolicy.automated.enabled,
  sync:.status.sync.status,health:.status.health.status,conditions:.status.conditions,
  changes:[.status.resources[]|select(.status!="Synced" or .requiresPruning)]}'
```

Expect stack then Grafana values, automatic sync off, Synced/Healthy and
no errors or changes. Check the Argo CD diff. Stop on unexpected differences,
missing resources or pruning. Only after a clean preview restore the policy.

```sh
a apply -f "$app"
grafana_ids
make monitoring-status
make monitoring-targets
```

Expect unchanged UIDs, healthy data sources and the same [dashboard inventory](#grafana-dashboards).
The pin and preview commands were tested locally in Bash and zsh. The live
handover still requires the checks above.
If the preview fails, run `pin_monitoring` again to restore the previous
registration and SHA with sync paused. Resolve the issue or revert the
layout through a reviewed PR. Repeat the paused preview from corrected
main before resuming. Never remove the claim or reinstall Grafana.

## Upgrade and recover

1. Save an encrypted backup of the private directory including Grafana's
   encryption key. Record the chart and Git revisions and PVC/node mappings
   with `a get applications -o wide`, `make monitoring-status`, `make logging-status`
   and `k get pv -o wide`. Before maintenance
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
5. Use `make credentials-status` to check all three annual certificate pairs.
   Before expiry arrange a reviewed replacement
   with the same SANs, update the corresponding TLS Secret and client trust,
   verify exporter reload and repeat the endpoint tests. Recover missing
   files from backup instead of generating credentials against existing data.

Upgrade, certificate rotation, disaster recovery and destructive procedures
are operational guidance. They are not part of first-install validation.

## Centralised logging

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

### Install and verify logging

Start in a clean, reviewed main checkout with the [first installation](#first-installation)
complete. Reuse its `k`, `a` and `m` functions. The monitoring Application stages
the Loki, Alloy and security PodMonitors and the [Grafana proxy](../../observability/grafana/values.yaml)
before the targets exist. On an existing installation this config file is a
subPath mount, so schedule a brief Grafana Recreate on the **same** PVC.
Prometheus stays the default. Wait to use Loki in Explore until ingestion starts.

```sh
l() { k -n logging "$@"; }
make status
make validate-argocd validate-monitoring validate-logging
a get applications,appprojects
k get ns logging --ignore-not-found
k get ds,sts -A
k get sc local-path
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
k apply -f environments/local/logging/namespace.yaml
k apply -f environments/local/logging/network.yaml
k apply -f environments/local/logging/access.yaml
make logging-init
a apply -f environments/local/projects/logging.yaml
l get networkpolicy,role,rolebinding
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
  k patch --local -f "environments/local/applications/$1.yaml" --type=merge \
    -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | a create -f -
}
inspect_logging() {
  a get application "$1" -o json | jq '.status | {sync,health,conditions,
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
a apply -f environments/local/applications/loki.yaml
a wait --for=jsonpath='{.status.sync.status}'=Synced application/loki --timeout=5m
l rollout status sts/loki --timeout=5m
a wait --for=jsonpath='{.status.health.status}'=Healthy application/loki --timeout=5m
inspect_logging loki
l get pod/loki-0 pvc/storage-loki-0
preview_logging alloy
inspect_logging alloy
```

Check sync **before** health. The Application can briefly report Healthy while
its first pod is still starting. The rollout waits for the Loki readiness probe.
Expect Loki Synced/Healthy and only four missing Alloy objects (account,
configuration, Service, DaemonSet). Stop on unexpected differences. Then activate
[Alloy](../../environments/local/applications/alloy.yaml).

```sh
a apply -f environments/local/applications/alloy.yaml
a wait --for=jsonpath='{.status.sync.status}'=Synced application/alloy --timeout=5m
l rollout status ds/alloy --timeout=5m
a wait --for=jsonpath='{.status.health.status}'=Healthy application/alloy --timeout=5m
inspect_logging alloy
l get pods -o wide
make logging-status
make monitoring-targets
make monitoring-resources
```

Allow at least two scrapes after both Applications are registered. Expect Synced/Healthy, one ready Alloy on each
node including the server, Loki passing its HTTP `/ready` probe, positive
ingestion and four added scrape targets. Use the [recovery guide](#recover-grafana-access) for proxy or authentication failures.

### What reaches Loki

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
  users and timestamps out of the index. The [trace pipeline](#distributed-tracing) shares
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

### Query and diagnose logs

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

### Initial measurements

On 1 January 2027 the ARM64 lab ran Loki 3.7.11 (chart 22.8.4) and
Alloy 1.23.0 (chart 1.17.0). All 25 targets were up. Six minutes in,
Loki used 35m CPU and 69Mi, Alloy used 54m and 233Mi combined and
the VM had 4,294Mi available. The claim directory occupied 920 KiB.
Kubelet volume metrics reflected the shared filesystem, so compare
directory sizes with `make monitoring-resources` over several days.

The initial sample had 11 in-memory streams and about 234 bytes/s over
two minutes after startup. That rate implies about 58 MiB of raw logs in
72 hours before compression and overhead. This short sample cannot
establish long-term capacity or expiration. All four namespaces returned
logs. Traefik and Alertmanager files were read but both containers had
zero lines in the last hour. A quiet container need not have a Loki stream.
No exact duplicates appeared in a 1,000-entry sample. After a label change,
older streams retain the old names until they expire.

### Verify Loki retention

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
l get pvc storage-loki-0 -o custom-columns='UID:.metadata.uid,PV:.spec.volumeName,STATUS:.status.phase'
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

### Recover logging

```sh
make monitoring-diagnose
l get ds,sts,pvc,networkpolicy
l get pods -o wide
inspect_logging loki
inspect_logging alloy
l get configmap loki -o json | jq -r '.data["config.yaml"]' | grep -E 'retention_|compaction_interval'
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
  with `a patch application NAME --type=merge -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}'`
  (substitute alloy then loki) before exceptional manual recovery.
- Before storage changes obtain downtime approval, quiesce writes and back up
  the complete consistent volume including WAL and markers off-node. Keep
  position data separately. Revert incompatible Git changes by reviewed PR,
  restore a compatible backup if needed and reapply the approved Application
  files in install order. Recheck health, existing PVC identity, historical
  and fresh queries. A retained claim cannot survive complete K3d deletion.
  No automatic prune or cascading deletion is enabled.

## Distributed tracing

A trace follows one request. Each span measures one operation, with its own
ID, timing and an optional parent ID. Traefik creates an incoming server
span and can create a child client span for the backend call. They share
one trace ID. Nginx has no SDK, so the waterfall ends at the proxy's view
of the call. A slow client span alone cannot tell you which backend function
was slow. No extra application or synthetic trace generator runs here.

```text
Browser → local Traefik → existing backend
            ├─ JSON access line → node Alloy → Loki
            └─ OpenTelemetry HTTP → alloy.logging.svc:4318/v1/traces
                                  → one Alloy → OTLP/gRPC → tempo.monitoring.svc:4317
                                                           → WAL + local blocks
Grafana Explore → Tempo :3200, Loki :3100, Prometheus :9090
Prometheus → PodMonitor → Tempo :3200 and Alloy :12345
```

[Traefik](../../environments/local/traefik.yaml) uses W3C `traceparent`
propagation. Its [parent-based sampler](https://github.com/traefik/traefik/blob/v3.8.1/pkg/observability/types/tracing.go)
keeps sampled parents, respects unsampled parents and samples all new roots
at rate 1. Internal endpoints are excluded. The observed pre-rollout rate
was about 0.2 service requests/s. Head sampling decides before the outcome
is known. If load grows, lower the root fraction consistently at ingress.
Tail sampling can select errors after spans arrive, but requires routing a
whole trace to one decision maker and buffering it. A ClusterIP selecting
one ready DaemonSet pod per connection cannot guarantee that affinity.

[Alloy](../../observability/alloy/values.yaml) accepts OTLP HTTP and gRPC
(`alloy.logging.svc:4317`). A producer uses one protocol. Only kube-system
Traefik is permitted today. To onboard an instrumented app, review the
[policy](../../environments/local/logging/network.yaml) and attribution
together. Give it a distinct service name, propagate W3C context, export
traces only and test child links. The current processor deliberately assigns
all input to traefik, kube-system and project2027. Never enable general input
without changing this rule. No collector needs a Kubernetes token.

OTLP and backend queries are plaintext inside this trusted single-tenant
cluster. [Policies](../../observability/prometheus/resources/network.yaml)
restrict Tempo writes to Alloy and HTTP to Prometheus and Grafana. Static
legacy ports in the upstream Service do not enable listeners. Only Grafana
provides the trace UI via the existing authenticated local HTTPS route.
Policy cannot authenticate a peer or restrict HTTP paths. Use authenticated
transport before crossing trust boundaries. Never put credentials or personal
data in URLs, baggage, span names or payloads. Traefik can include request
metadata on the first hop. No extra headers or bodies are requested. Before
export Alloy drops events, clears status text and trace state, replaces names,
and retains only response status plus fixed resource identity. Access logs
allow only IDs, duration and response status in addition to logger metadata.
IDs stay in lines, never Loki index labels.

The limiter checks heap every second, refusing spans at 144MiB with 32MiB
of spike allowance. The Go soft target is 180MiB within 256MiB per shared
collector. This cannot guarantee bounded RSS. Batches flush at 64 spans or
2s, capped at 128 spans. One worker drains up to 64 queued batches with
1–10s backoff for up to 60s per retryable failure. Saturation, restarts
and prolonged outages can lose telemetry. Retries can duplicate spans.
Do not add a second exporter or count received spans as unique requests.

### Install tracing

From reviewed main, use the [first installation functions](#first-installation)
and [logging helpers](#install-and-verify-logging). On existing installations
merging values rolls Alloy and briefly restarts the single Grafana replica on
its existing PVC. Arrange approval and backups before merging. Grafana's Tempo
connection can be unavailable until the backend is registered. K3s rolls
Traefik separately. Never use `helm install` alongside Argo CD.

```sh
make validate
make status
make logging-status
make monitoring-resources
a get applications
m get networkpolicy
m get sts,svc,pvc
k -n kube-system get helmchart traefik
k -n kube-system get helmchartconfig traefik --ignore-not-found
k apply --dry-run=server -f environments/local/traefik.yaml
```

Expect healthy logging, working local-path storage, no conflicting Tempo
resources or custom Traefik overrides and both monitoring policies present.
Wait for monitoring and Alloy to reconcile main. Review existing overrides
before continuing. Never overwrite another owner's configuration. CI uses
`make validate-logging` for all three checksum-verified native binaries,
including `tempo -config.verify=true`, and the ingress privacy checks.
`make validate-monitoring` checks the rendered Grafana and PodMonitor.
For a private repo configure [read access](argocd.md#local-dashboard-and-repository-access)
for project tempo too.

```sh
k diff -f environments/local/monitoring/access.yaml
k diff -f environments/local/logging/network.yaml
k apply -f environments/local/monitoring/access.yaml
k apply -f environments/local/logging/network.yaml
a apply -f environments/local/projects/tempo.yaml
preview_logging tempo
inspect_logging tempo
```

Diff exit 1 means differences. Review only the [writer exception](../decisions/0004-local-gitops.md#tracing-ownership)
and the two Alloy traffic paths on upgrade. Skip preview creation for
an existing Application. Wait for comparison, inspect again and expect only
five missing resources on first registration (account, ConfigMap, two Services
and StatefulSet), no pruning or shared resources. Verify the [pin](../../environments/local/applications/tempo.yaml),
main SHA and destination before enabling reconciliation.

```sh
a apply -f environments/local/applications/tempo.yaml
a wait --for=jsonpath='{.status.sync.status}'=Synced application/tempo --timeout=5m
m rollout status sts/tempo --timeout=5m
a wait --for=jsonpath='{.status.health.status}'=Healthy application/tempo --timeout=5m
m get pod/tempo-0 pvc/storage-tempo-0
l rollout status ds/alloy --timeout=5m
l get svc alloy
l get endpointslices -l kubernetes.io/service-name=alloy
make monitoring-targets
```

Expect one Ready Tempo pod, a Bound 5Gi local-path claim, three collector
endpoints and both OTLP ports. Allow two scrapes for [full coverage](#start-with-coverage) including Sealed Secrets
and all three Grafana connections. Enable the real producer last.

```sh
k apply -f environments/local/traefik.yaml
k -n kube-system get jobs -l helmcharts.helm.cattle.io/chart=traefik
k -n kube-system get deploy traefik -o json | jq -e '
  .spec.template.spec.containers[0].args | index("--tracing.otlp.http.endpoint=http://alloy.logging.svc:4318/v1/traces") != null'
k -n kube-system rollout status deploy/traefik --timeout=5m
```

Wait for the K3s Helm job and repeat the argument check until true before
checking rollout. A previous revision can still report Ready.

### Verify tracing

Open [Grafana Explore](https://grafana.localhost:8443/explore). A normal
request through the existing Nginx route also exercises the real proxy.

```sh
curl --noproxy '*' --resolve nginx.lab.test:8080:127.0.0.1 -fsS -o /dev/null \
  -w '%{http_code}\n' http://nginx.lab.test:8080/
make tracing-status
make logging-status
make monitoring-targets
make monitoring-resources
```

Expect HTTP 200. Allow export, batching and scraping before repeating.
The status check looks back 15 minutes through Grafana. A quiet interval
can be empty even with a healthy backend. Use **Tempo → TraceQL** to search.

```traceql
{ resource.service.name = "traefik" }
{ resource.service.name = "traefik" && kind = server } > { kind = client }
```

The first finds requests, the second requires a direct client child.
Open a result, copy its trace ID and query that ID in Tempo. Compare start
times, durations, span IDs and parent IDs in the waterfall. A direct proxy
response may have no backend child. Use a server span's logs link and
compare to this Loki query, substituting its 32 hex digits.

```logql
{namespace="kube-system",container="traefik"} |= "<trace-id>"
```

Expand the JSON line and use **Open trace** to return to Tempo. For an
unsampled parent there may be a log without a stored trace. Compare clocks
and retention. The metrics link opens aggregate Traefik request rates over
the surrounding time window. It cannot prove causality. Without trace-linked
exemplars, do not infer an individual trace from a histogram bucket. No
metrics generator, service graph, remote write or extra metrics pipeline
is needed.

### Diagnose and recover tracing

```sh
make monitoring-diagnose
inspect_logging tempo
m describe pvc storage-tempo-0
m get configmap tempo -o jsonpath='{.data.tempo\.yaml}'
l get ds alloy
k -n kube-system get deploy traefik
```

Expect healthy revisions, a mounted claim and both retention settings at
72h. In Prometheus discover the actual collectors' metric names before
querying. An absent counter is different from a counter at zero.

```promql
up{job=~"monitoring/(tempo|alloy)"}
count by (__name__) ({job=~"monitoring/(tempo|alloy)",__name__=~".*(spans|queue|discarded|request_duration_seconds_count).*"})
sum by (pod) (rate(container_cpu_usage_seconds_total{container=~"tempo|alloy",job="kubelet",metrics_path="/metrics/cadvisor"}[5m]))
sum by (pod) (container_memory_working_set_bytes{container=~"tempo|alloy",job="kubelet",metrics_path="/metrics/cadvisor"}) / 1048576
```

- Missing traces with no receiver increments suggest sampling, a missing
  Helm override, a Service selector or policy failure. Check both ends
  and confirm the producer actually processed traffic. If accepted spans
  rise but sent spans stall, inspect the exporter queue and Tempo readiness.
  Look for memory refusal, retry exhaustion or rejected spans. Do not
  broaden network access to troubleshoot.
- For a Grafana 401 use [access recovery](#recover-grafana-access).
  A 502 with healthy ingestion suggests a query policy or data source issue.
  Check UID `tempo`, port 3200 and the selected time range. Look for a
  missing `trace_id` field or a changed derived-field regex if links fail.
- [Tempo](../../observability/tempo/values.yaml) runs the distributor,
  live store, query and backend work in [one process](https://grafana.com/docs/tempo/latest/set-up-for-tracing/setup-tempo/plan/deployment-modes/).
  Search competes with writes. Its WAL and blocks share `/var/tempo`
  on one node. Inspect `make monitoring-resources` daily. At 1Gi/day
  the three-day block estimate leaves 2Gi for WAL, compaction and delays.
  Investigate growth before that threshold. Local-path does not enforce
  a 5Gi hard limit. Reduce sampling at the source under sustained pressure.
  Distributed Tempo 3 separates scaling and failure domains with a durable
  Kafka-compatible queue and shared storage, an unjustified cost here.
- Record a recent searchable ID, UTC time, claim UID and usage privately.
  After 72h plus block completion, retention and deletion cycles, look it
  up again alongside a fresh positive control on the same claim. Require
  evidence of backend deletion as well as an expired search result.
  A missing ID after a rebuild or a failed query proves nothing. Never
  delete a live claim to test retention.

For upgrades update the chart, SHA, matching image digest and both native
checksum pins together. Render and diff the StatefulSet, ports, storage
and data sources. Stop on replacement or incompatible formats. Review
the new Application revision separately after merge. Check the packaged
Traefik chart before every K3s upgrade. Maintain an independent, consistent
backup of WAL and blocks before destructive changes. A node loss can lose both.

For rollback first restore the previous reviewed HelmChartConfig. If this
was the first override, disable the two additions without removing the
controller or touching the K3s HelmChart. Review live settings first and
use only when this file owns the entire override.

```sh
k -n kube-system get helmchartconfig traefik -o name
k -n kube-system patch helmchartconfig traefik --type=merge \
  -p '{"spec":{"valuesContent":"tracing:\n  otlp:\n    enabled: false\naccessLog:\n  enabled: false\n"}}'
k -n kube-system rollout status deployment/traefik --timeout=5m
```

Wait for the new Helm job, confirm the exporter flag is gone and repeat
the HTTP test. Reapply the reviewed override to resume. For backend or
collector regressions revert the affected values via PR, preserve the
isolation policy and claim, and reconcile the previous compatible chart
revision. Restore the matching operator-owned policy only after senders
are safe. Avoid a blind full revert that leaves an unprotected backend.
Verify ingestion and access again after recovery. Never use Helm rollback,
force sync, prune or remove PVCs to fix a collector fault.
