# Distributed tracing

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

## Install tracing

From reviewed main, use the [first installation functions](monitoring.md#first-installation)
and [logging helpers](logging.md#install-and-verify-logging). On existing installations
merging values rolls Alloy and briefly restarts the single Grafana replica on
its existing PVC. Arrange approval and backups before merging. Grafana's Tempo
connection can be unavailable until the backend is registered. K3s rolls
Traefik separately. Never use `helm install` alongside Argo CD.

```sh
make validate
make status
make logging-status
make monitoring-resources
argo get applications
mon get networkpolicy
mon get sts,svc,pvc
lab -n kube-system get helmchart traefik
lab -n kube-system get helmchartconfig traefik --ignore-not-found
lab apply --dry-run=server -f environments/local/traefik.yaml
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
lab diff -f environments/local/monitoring/access.yaml
lab diff -f environments/local/logging/network.yaml
lab apply -f environments/local/monitoring/access.yaml
lab apply -f environments/local/logging/network.yaml
argo apply -f environments/local/projects/tempo.yaml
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
argo apply -f environments/local/applications/tempo.yaml
argo wait --for=jsonpath='{.status.sync.status}'=Synced application/tempo --timeout=5m
mon rollout status sts/tempo --timeout=5m
argo wait --for=jsonpath='{.status.health.status}'=Healthy application/tempo --timeout=5m
mon get pod/tempo-0 pvc/storage-tempo-0
logging rollout status ds/alloy --timeout=5m
logging get svc alloy
logging get endpointslices -l kubernetes.io/service-name=alloy
make monitoring-targets
```

Expect one Ready Tempo pod, a Bound 5Gi local-path claim, three collector
endpoints and both OTLP ports. Allow two scrapes for [full coverage](monitoring.md#start-with-coverage) including Sealed Secrets
and all three Grafana connections. Enable the real producer last.

```sh
lab apply -f environments/local/traefik.yaml
lab -n kube-system get jobs -l helmcharts.helm.cattle.io/chart=traefik
lab -n kube-system get deploy traefik -o json | jq -e '
  .spec.template.spec.containers[0].args | index("--tracing.otlp.http.endpoint=http://alloy.logging.svc:4318/v1/traces") != null'
lab -n kube-system rollout status deploy/traefik --timeout=5m
```

Wait for the K3s Helm job and repeat the argument check until true before
checking rollout. A previous revision can still report Ready.

## Verify tracing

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

## Diagnose and recover tracing

```sh
make monitoring-diagnose
inspect_logging tempo
mon describe pvc storage-tempo-0
mon get configmap tempo -o jsonpath='{.data.tempo\.yaml}'
logging get ds alloy
lab -n kube-system get deploy traefik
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
- For a Grafana 401 use [access recovery](monitoring.md#recover-grafana-access).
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
lab -n kube-system get helmchartconfig traefik -o name
lab -n kube-system patch helmchartconfig traefik --type=merge \
  -p '{"spec":{"valuesContent":"tracing:\n  otlp:\n    enabled: false\naccessLog:\n  enabled: false\n"}}'
lab -n kube-system rollout status deployment/traefik --timeout=5m
```

Wait for the new Helm job, confirm the exporter flag is gone and repeat
the HTTP test. Reapply the reviewed override to resume. For backend or
collector regressions revert the affected values via PR, preserve the
isolation policy and claim, and reconcile the previous compatible chart
revision. Restore the matching operator-owned policy only after senders
are safe. Avoid a blind full revert that leaves an unprotected backend.
Verify ingestion and access again after recovery. Never use Helm rollback,
force sync, prune or remove PVCs to fix a collector fault.
