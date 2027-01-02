# Service reliability, alerts and incidents

Use this runbook when a service objective, an alert or a user report needs
investigation. Define the [monitoring shell functions](monitoring.md#first-installation)
first. Use the [monitoring runbook](monitoring.md) for installation,
dashboards, collection problems and capacity.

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
   [target checks](monitoring.md#start-with-coverage). Inspect the last evaluation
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
   and [dashboard provisioning](monitoring.md#provision-verify-and-recover). For rollback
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
[private access](monitoring.md#private-access). Run `make monitoring-alerts` for a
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
| Storage | KubePersistentVolumeFillingUp checks projected exhaustion and critically low free space. Local-path reports the [shared filesystem](monitoring.md#local-volumes). Monitor TSDB compaction, reloads and ingestion separately. |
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
| SealedSecretReconciliationFailed | A Synced condition has been false or unknown for five minutes. Follow [safe diagnostics](sealed-secrets.md) before retrying. |
| AlloyLogDeliveryLoss | Warning if Alloy writer drops increased over 10m and the condition lasts 2m. A single loss can keep the rolling condition true. Inspect [log delivery](logging.md#query-and-diagnose-logs), rejections and disk. Excludes intentional processing drops. An absent writer series requires separate discovery checks. |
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
3. Use the [shell helpers](monitoring.md#first-installation) and run
   `mon get prometheusrule,alertmanager,alertmanagerconfig`,
   `mon get events --sort-by=.lastTimestamp` and `argo get applications`.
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
   `mon get secret NAME -o name`, then revert the policy and reference in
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

## Incident response

Use UTC throughout. The following checks are read-only on the dedicated
cluster. Run from the repo root, with the [shell functions](monitoring.md#first-installation)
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
argo get applications
git log -5 --oneline
```

Expect `k3d-project2027`, healthy API, three Ready nodes and available
controllers. Compare cluster warning timestamps and restart evidence with
current readiness. A container's last exit survives recovery. Events expire.
Check the actual GitOps revision against protected main, not just local HEAD.
Verify [coverage](monitoring.md#start-with-coverage), [log delivery](logging.md#query-and-diagnose-logs)
and [real trace retrieval](tracing.md#verify-tracing) independently. A missing Tempo
registration warns during target checks and fails the trace check. A Grafana
data source definition alone cannot serve traces.

3. **Build a timeline.** Use the [dashboard sequence](monitoring.md#follow-a-symptom)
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
lab -n "$ns" get pods -o wide
pod=$(lab -n "$ns" get pods -l app.kubernetes.io/name=nginx -o jsonpath='{.items[0].metadata.name}')
lab -n "$ns" describe pod "$pod"
lab -n "$ns" get events --field-selector "involvedObject.name=$pod" --sort-by=.lastTimestamp
lab -n "$ns" logs "$pod" -c nginx --since=15m --tail=50
lab -n "$ns" logs "$pod" -c nginx --previous --tail=50
lab -n "$ns" get svc,ingress,networkpolicy
lab -n "$ns" get endpointslices -l kubernetes.io/service-name=nginx
lab -n kube-system get endpointslices -l kubernetes.io/service-name=kube-dns
```

Expect a scheduled Ready pod, successful probes, two ready Nginx backends
and a CoreDNS endpoint. Previous logs require a previous container. Skip
that command for a first start. Never attach raw logs, environment or
sensitive annotations to an incident.

| Symptom | Discriminating evidence and recovery |
| --- | --- |
| Pending or missing pod | `FailedScheduling` identifies resource, taint or affinity mismatch. Compare `lab describe nodes`, requests and [placement rules](../labs/workload-basics.md#diagnose-missing-replicas). With no pod, check ReplicaSet FailedCreate events and [quota](../labs/workload-basics.md#inspect-the-budget). Revert the offending request or constraint. |
| ImagePullBackOff | Inspect the earliest pull event for missing digest, ARM64 platform, DNS or registry denial. Verify the pinned image and access privately. Restore a known-good digest. |
| CrashLoopBackOff or probe failure | Check exit, previous logs, command and mounted config. Readiness removes a backend from ready endpoints. Startup and liveness failures can restart a container. Compare port, path, timeouts and cold-start latency before adjusting probes. |
| OOMKilled or eviction | Compare last reason and time with limits, working set, node conditions and `Evicted` events. Exit 137 alone is inconclusive. Separate cgroup exhaustion from MemoryPressure or DiskPressure. Stop growth via an approved rollback and verify stable usage. |
| CPU throttling | Compare [throttled periods](monitoring.md#review-resource-efficiency), CPU limit, VM contention, scrape or request latency and reload success. Investigate retries and bursts before raising limits. |
| NodeNotReady or pressure | Check node conditions, `lab -n kube-node-lease get leases`, Docker stats and [control plane](k3d.md#investigate-the-control-plane-and-network). Several simultaneous failures may share one VM. Preserve storage and investigate host pressure before any approved recovery. |
| Pending PVC or full disk | `lab get pvc -A` and `mon describe pvc grafana-data` show binding and events. Check consumer placement with WaitForFirstConsumer, PV affinity, free bytes and inodes. See [storage troubleshooting](../labs/storage-basics.md#troubleshooting). Protect backups, limit growth and never erase WAL or claims. |
| Service or DNS failure | Compare selectors, ready addresses, protocol, targetPort and both policy directions. Compare a known-good client's FQDN and ClusterIP results. Inspect CoreDNS readiness, DNS policy and [forwarding](k3d.md#dns-forwarding-warning) before changing DNS. Node resolution differs from pod DNS. |
| TLS or ingress error | Use [trusted local checks](monitoring.md#private-access) and the [actual Host route](../labs/workload-basics.md#verify-the-route-from-macos). Check clock, SAN, CA and certificate dates. An unmatched host can return 404. Investigate refused upstream connections or protocol mismatch for 502, absent ready endpoints for 503, and latency, policy or upstream timeouts for 504. Confirm the response origin before blaming Traefik. |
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
