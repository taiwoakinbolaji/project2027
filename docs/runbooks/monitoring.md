# Local Kubernetes monitoring

Start in the repository root on macOS after [infrastructure setup](infrastructure-setup.md)
and [Argo CD](argocd.md). Use a clean checkout of reviewed main. Stop on
unexpected results. The [ownership decision](../decisions/0004-local-gitops.md#monitoring-ownership)
separates one-time privileged steps from continuous delivery.

## Overview

For [centralised logging](logging.md),
register Loki before Alloy, then run `make logging-status`. Select **Loki**
in [Grafana Explore](https://grafana.localhost:8443/explore). The logging
namespace has no external endpoint. A single 5Gi claim holds 72h of logs
subject to ingestion, disk capacity and compaction delay.

Follow [distributed tracing](tracing.md)
to register [Tempo](../../environments/local/applications/tempo.yaml) and enable
the existing Traefik controller last. Check `make tracing-status` and open
**Explore → Tempo** to follow ingress spans into matching Loki access logs.

The [monitoring Application](../../environments/local/applications/monitoring.yaml)
pins **kube-prometheus-stack 96.14.0** (Operator 0.96.0). It renders one chart
with [stack values](../../observability/prometheus/values.yaml) followed by
[Grafana values](../../observability/grafana/values.yaml). Edit Grafana settings
and [project dashboards](../../observability/grafana/dashboards/) together.
The [monitoring resources](../../observability/prometheus/resources/) include
the dashboard ConfigMap. Grafana upgrades with the stack.

For an existing single-file installation, [pause monitoring before merging
the layout change](migrations.md#move-to-separate-grafana-values).
Routine changes follow protected main. Automatic sync and self-healing are
on. Pruning is off. Operators separately review
CRDs, namespace access and private credentials.

```text
Mac browser → loopback 8443 → K3d → Traefik TLS → ClusterIP Services
Pod logs → Alloy per node → Loki ← Grafana Explore
K3s audit → server Alloy → Loki ruler → local Alertmanager
Single Falco pilot → node Alloy → Loki
Traefik → Alloy OTLP Service → Tempo ← Grafana Explore
Grafana → Prometheus → Alertmanager (local routing, external delivery disabled)
               ↓ scrape every 30s
API server · kubelets/cAdvisor · Node Exporter · kube-state-metrics · platform pods
```

| Local URL | Access |
| --- | --- |
| [Grafana](https://grafana.localhost:8443/) | Grafana login as admin, anonymous access disabled |
| [Prometheus](https://prometheus.localhost:8443/) | Traefik BasicAuth as observer |
| [Alertmanager](https://alertmanager.localhost:8443/) | Same middleware and observer credentials |

The Mac resolves these names to loopback. Verify the local TLS certificate
before trusting it. [Private access](#private-access)
uses explicit certificate trust and local credentials outside Git.
For a stale Grafana login use the [admin recovery procedure](#recover-grafana-access)
to keep the database, bootstrap Secret and local client credentials aligned.

Start with the [platform overview](https://grafana.localhost:8443/d/project2027-platform).
Use its seven upstream links to investigate a node, namespace, workload or
scrape problem. The [dashboard runbook](#grafana-dashboards)
explains filters, missing series, Git provisioning and recovery.

Open [Service reliability](https://grafana.localhost:8443/d/project2027-slo)
to compare Grafana and Prometheus backend availability, five-second latency
and rolling 24h error budgets. Check coverage first. A sleeping Mac or low
traffic can leave the verdict unknown. See the [SLO runbook](reliability.md#service-reliability).

Prometheus stores time series and evaluates rules. The Operator reconciles
its configuration and StatefulSets. ServiceMonitors select Services and
their endpoints. PodMonitors select Argo CD, Traefik, Loki, Alloy, Tempo,
Sealed Secrets, cert-manager and the optional security collectors'
metrics ports directly. Definitions must be in monitoring with
`release: monitoring`. Node Exporter measures each Linux node, kubelets
report container usage, and kube-state-metrics reports Kubernetes object
state. In Grafana Explore, compare `count by (job) (up)` with
`sum by (job) (up)` to distinguish discovery from availability. Compare
`kube_deployment_spec_replicas` with `kube_deployment_status_replicas_available`
to find a workload shortfall. See the [verified PromQL guide](#verify-collection)
for recorded metrics, resource ratios, restart counters, latency percentiles
and scrape costs.

Monitoring requests 430m CPU and 1104Mi including reloaders and proxies.
Loki and the shared Alloy collectors add 205m CPU and 544Mi across three nodes.
The audit reader and Falco pilot together request another 120m CPU and 304Mi.
After their manual sync, run `make security-status` before the private
readiness review. See [Security events](https://grafana.localhost:8443/d/project2027-security).
Tempo requests 75m CPU and 256Mi with a 5Gi claim and 72h retention.
All nodes share **one** 4 CPU,
8 GiB VM. Prometheus has a 5Gi claim and expires blocks at 3d or 3GB,
leaving room for the WAL and compaction. Grafana keeps SQLite on 1Gi.
Claims survive normal workload replacement. Node loss or deletion of
local-path claims can destroy data. Back up separately.

Use `make monitoring-alerts` to compare pending and firing alerts with
Alertmanager routing, silences and inhibition. See the
[alerting runbook](reliability.md#alerting) before changing
rules or staging a routing Secret. Slack and email remain inactive.

For [incident triage](reliability.md#incident-response) and
[capacity planning](#capacity-planning), start with
the platform overview. Check log delivery separately from scrape health.
`make tracing-status` requires a registered Tempo backend and real traffic.

Run `make monitoring-status` for both revisions, component readiness, PVCs
and URLs. Use `make monitoring-targets` to find failed scrapes and check the
Alertmanager connection and Grafana data sources. Check selectors and ports for missing jobs.
For pod failures inspect `make monitoring-diagnose` and check pressure with
`make monitoring-resources`. Review [resource efficiency](#review-resource-efficiency)
and [verify retention](logging.md#verify-loki-retention) after the window elapses.
Before upgrading, back up all four stores, check CRD compatibility,
run `make validate` and follow the
[upgrade and recovery sequence](#upgrade-and-recover).

## First installation

Use zsh or Bash at the checkout root. The [shared helpers](../../scripts/lab-shell.sh)
define `lab`, `argo` and `mon`. Confirm the dedicated target, chart checks and
local utilities.

```sh
set -o pipefail
source scripts/lab-shell.sh
command -v htpasswd openssl
make status
make argocd-status
lab get sc local-path
lab get crds -o name | grep monitoring.coreos.com
lab get ns monitoring --ignore-not-found
lab get pvc,ingress -A
argo get appprojects,applications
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
lab apply --dry-run=server --server-side --field-manager=project2027-crds --validate=strict -f "$crds"
lab diff --server-side --field-manager=project2027-crds -f "$crds"
```

After reviewing the additions, install the definitions first. Wait for API
discovery before installing the scoped [permissions](../../environments/local/monitoring/access.yaml)
and private inputs. The Grafana claim waits for its first consumer.

```sh
lab apply --server-side --field-manager=project2027-crds -f "$crds"
lab wait --for=condition=Established --timeout=90s -f "$crds"
lab apply -f environments/local/monitoring/namespace.yaml
```

**Stop before continuing.** Restore the protected local monitoring directory.
Follow [Sealed Secrets](sealed-secrets.md) through controller
bootstrap, key recovery, CLI setup and certificate checks. Validate the
committed metrics-auth ciphertext against the restored controller. A new key
or a new password cannot recover the existing login. For an independent lab
follow the resealing procedure before registering monitoring.

```sh
lab apply -f environments/local/monitoring/access.yaml
make monitoring-init
mon get pvc
make argocd-upgrade
make argocd-status
argo apply -f environments/local/projects/monitoring.yaml
```

Before registering monitoring complete [certificate installation](tls.md#installation)
and confirm all four leaves are Ready. The operator's monitoring-tls pair
is retained as rollback material. Traefik consumes the managed leaves.

Initialization creates missing TLS, bcrypt, Grafana and [routing](reliability.md#change-routing-safely)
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
lab patch --local -f environments/local/applications/monitoring.yaml --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | argo create -f -
argo get application monitoring -o json | jq '.status | {sync,conditions,resources}'
```

If the comparison is clean apart from missing new resources, activate the
reviewed policy. A first apply can warn about a missing last-applied annotation.
Argo CD reconciles the verifier before the authentication middleware, then
renders the stack and routes. The Operator creates both StatefulSets.
Never run Helm install for this stack.

```sh
argo apply -f environments/local/applications/monitoring.yaml
make monitoring-status
make argocd-verify
```

Allow several minutes for pulls and scrapes. Expect Synced/Healthy on
the chart version and Git SHA, three Ready exporter pods, single instances
of all other components, two Bound claims and unchanged Nginx health.

## Private access

Traefik terminates TLS on the existing loopback port. Argo CD keeps its
separate TLS passthrough. Verify names, dates, fingerprint and authentication
without printing credentials. Use the [local URLs](#overview).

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

Run [`make credentials-status`](sealed-secrets.md#verify-operator-credentials)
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
mon get deploy monitoring-grafana
mon get pvc grafana-data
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
synchronised password for the browser. Refresh the [encrypted operator backup](sealed-secrets.md#protect-the-operator-files).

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
See [adoption and rollback](sealed-secrets.md#adopting-metrics-authentication).

Traefik BasicAuth protects Prometheus and Alertmanager. The name observer grants no special
read-only role. Treat Alertmanager access as sensitive because a user can
silence alerts. Prometheus admin API is off. [NetworkPolicy](platform-security.md#platform-network-isolation) isolates
ingress by default. Only explicit workload and port pairs admit UI,
query, scrape and notification traffic. [Grafana egress](platform-security.md#verify-grafana-egress)
permits cluster DNS and the three configured data sources. Review the
network contract before adding a plugin or another remote endpoint. Internal traffic uses Services and EndpointSlices.
Node Exporter runs with host networking and read-only host mounts for the
K3d Linux node root, /proc and /sys. It needs neither privileged mode nor
host PID access. A TLS proxy on 9100 authenticates projected tokens and
checks Kubernetes authorization before forwarding to loopback.
The proxy uses a read-only root. Review the [node exceptions](platform-security.md#container-and-filesystem-review)
and [rollout checks](platform-security.md#rollout-and-rollback) before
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
   mon rollout status deployment/monitoring-grafana --timeout=180s
   mon get cm monitoring-grafana -o json | jq -r '.data["dashboardproviders.yaml"]'
   mon get cm project2027-grafana -o json | jq -r '.data[] | fromjson | .uid'
   mon logs deploy/monitoring-grafana -c grafana --since=10m | grep -i provisioning
   make monitoring-resources
   ```
   Expect Synced/Healthy on merged main, Ready Grafana, both paths,
   UIDs `project2027-platform` and `project2027-slo`, and no provisioning errors. A quiet log
   window is normal. Check Grafana against its 512Mi limit. A measured
   374Mi peak left little headroom under the previous 384Mi limit.
3. Allow kubelet propagation plus one polling cycle, reload the overview
   and repeat the filter and detail checks. After a maintenance restart
   use the same checks. A dashboard JSON change needs no forced restart.
4. For a missing dashboard check `mon describe deployment monitoring-grafana`
   and `mon get cm -l grafana_dashboard=1` for mount names. Inspect pod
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

Compare discovered and successful scrapes by job. With cert-manager and [Sealed Secrets](sealed-secrets.md), expect 25 targets in 12 jobs
before [logging](logging.md), 29 in 14 jobs after logging, 30 in 15 jobs with Tempo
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
mon get pods -o wide
mon logs deploy/lab-operator --tail=30
mon get servicemonitor,podmonitor --show-labels
mon get endpointslices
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
| No StatefulSet or Pending | Review Operator logs, events, storage class, node affinity and free capacity. Inspect a named pod with `mon describe pod NAME`. Never delete the claim to reschedule. |
| 404, 401 or 503 | Verify the exact HTTPS hostname, middleware Secret, local credentials and ready backend endpoints respectively. For Grafana check the internal data source URL and NetworkPolicy. |
| OOM or rising disk use | Compare usage with limits and VM headroom. Reduce unnecessary series or retention through review before resizing. |

If the Operator exits with `missing permission on status subresource`,
check its startup permissions even for unused Probes and AlertmanagerConfigs.

```sh
for resource in probes alertmanagerconfigs; do
  mon auth can-i update "$resource.monitoring.coreos.com" --subresource=status \
    --as=system:serviceaccount:monitoring:lab-operator \
    --as-group=system:authenticated --as-group=system:serviceaccounts --as-group=system:serviceaccounts:monitoring
done
lab diff -f environments/local/monitoring/access.yaml
```

Both reviews should say yes. Restore the reviewed namespace Role using
the bootstrap access step and let kubelet retry. Expect two Ready
StatefulSets. Warnings about cluster-wide event emission or disabled
PrometheusAgent and Thanos controllers do not require wider privileges.

For route isolation use `make monitoring-forward APP=prometheus` on 19090,
`APP=alertmanager` on 19093 or `APP=grafana` on 13000. Use HTTP on
127.0.0.1 for diagnostics and Ctrl-C to close. These bypass Traefik auth.
Grafana normally requires its HTTPS origin for session cookies.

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
lab top nodes
lab top pods -A --containers
lab describe nodes
lab get quota -A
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

### Reproduce the key measurements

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

For the [recorded snapshot](../records/2027-01-01-capacity.md#local-snapshot), compare the busiest replica of each container at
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

## Upgrade and recover

1. Save an encrypted backup of the private directory including Grafana's
   encryption key. Record the chart and Git revisions and PVC/node mappings
   with `argo get applications -o wide`, `make monitoring-status`, `make logging-status`
   and `lab get pv -o wide`. Before maintenance
   [back up data outside the VM](k3d.md#backup-and-rebuild) using a consistent
   copy during approved downtime. A retained claim is no backup. local-path
   uses Delete reclaim and node loss may be permanent.
2. Review upstream migration notes, stored CRD versions, image indexes,
   chart hash, Operator RBAC, rules and matching promtool checksums. Run
   `make validate`. For coordinated upgrades pause delivery before merging
   the reviewed change. Check that no operation is active.
   ```sh
   argo patch application monitoring --type=merge -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}'
   argo get application monitoring -o json | jq '{auto:.spec.syncPolicy.automated,operation:.operation}'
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
