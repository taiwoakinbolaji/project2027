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

Initialization creates missing TLS, bcrypt, Grafana and discard-receiver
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

## Verify collection

Use Prometheus Query or Grafana Explore with Prometheus selected. Run each
line separately after at least two scrapes. Read the results as healthy
targets by job, CPU busy %, memory used %, filesystem used %, pods by
phase, CPU cores, working set MiB, container restarts and available replicas.

```promql
count by (job) (up == 1)
100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])))
100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)
100 * (1 - node_filesystem_avail_bytes{fstype!~"tmpfs|overlay"} / node_filesystem_size_bytes)
sum by (phase) (kube_pod_status_phase == 1)
sum by (namespace) (rate(container_cpu_usage_seconds_total{container!="",container!="POD"}[5m]))
sum by (namespace) (container_memory_working_set_bytes{container!="",container!="POD"}) / 1024^2
sum by (namespace) (kube_pod_container_status_restarts_total)
kube_deployment_status_replicas_available
```

Compare `up == 0` (failed scrapes) with the expected jobs. An absent job
has no up series. Look for three kubelets with separate cAdvisor paths,
three Node Exporters, the API, kube-state-metrics, monitoring services,
Traefik and the three Argo CD components. K3s uses SQLite here. There is
no etcd target. Controller manager, scheduler and proxy metrics are on
node loopback. Keep them private. Skip a duplicate DNS Service and skip
Nginx HTTP scraping because it serves HTML. Its pods and Deployment
are visible through cAdvisor and kube-state-metrics.

The first live check found 21 distinct scrape URLs but overlapping K3s
metric families. The API and kubelet jobs together exposed over 130,000
samples per interval, including API histograms on the server kubelet.
The [filters](../../observability/prometheus/values.yaml) keep API request,
certificate and availability signals on the API job and node agent metrics
on the kubelet job. cAdvisor has separate filters. Compare
`sum by (job) (scrape_samples_scraped)` with
`sum by (job) (scrape_samples_post_metric_relabeling)` to measure the
reduction in stored samples. These filters still transfer the response.
Check new rules against this selection before enabling them. The built-in
Watchdog alert should reach the internal Alertmanager with no external
notifications. Metrics Server
continues to supply kubectl top. Restrict collectors and monitor labels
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
