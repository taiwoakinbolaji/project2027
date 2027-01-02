# ADR 0004 — Bootstrap Argo CD with Helm and deliver workloads from Git

Accepted on 2026-12-30 for the dedicated K3d cluster. It started with Nginx and
now also records monitoring, logging, tracing and credential ownership.

## Ownership and flow

```text
operator ── Helm archive + local values ──> argocd namespace and CRDs
operator ── kubectl ──> namespace, policies, RBAC, project and Application
reviewed PR → protected main → repo server → Kustomize → controller
                                                            ↓
                                   Kubernetes API → platform-lab
```

GitHub Actions validates changes without cluster credentials. Argo CD
compares Git with live state periodically. The initial manual sync established
ownership. We now approve Nginx workload changes at PR review so the controller
can apply an out-of-sync revision without a second approval in the dashboard.
Enable self-healing for the three Nginx objects. The paused test showed
that changing only the rollout surge allowance produced OutOfSync while
both pods stayed Ready. Health alone cannot establish agreement with Git.
Bound retries per operation so transient failures can recover without
retrying indefinitely. Keep pruning disabled. There is no ordered migration
or prerequisite job between these three resources requiring hooks or waves.
Redis caches results. The API server serves the UI. The
application controller watches the workload and its children. Bootstrap
files require explicit application after review, including after a rebuild.

## Dashboard access

Helm owns one [Traefik TCP route](../../bootstrap/argocd/values.yaml) via
the chart's `extraObjects`. An exact TLS hostname on the existing loopback
port lets the dashboard and API share port 8443 with future routes.
TLS passthrough keeps termination and authentication at Argo CD. We kept
the internal ClusterIP and disabled the chart's separate HTTP Ingress.
No new controller, node port, public DNS or VM port mapping is needed.

The Mac resolves `argocd.localhost` directly, avoiding an administrator
edit to the hosts file. A per-user, hostname-scoped trust entry limits
trust to one server certificate. The trade-off is manual annual renewal
and a separate trust step per client. The operator owns the TLS Secret
outside Helm and Git. Keep port forwarding for [recovery](../runbooks/argocd.md#dashboard-recovery).

## Decision and alternatives

Use the [upstream chart](https://github.com/argoproj/argo-helm/releases/tag/argo-cd-10.21.1)
as a standalone release. Its package includes its dependencies. A wrapper
chart and a second dependency lock would add no configuration. The
[archive pin](../../bootstrap/argocd/chart.yaml) covers the complete
package, including the CRDs used by validation. Chart 10.21.1 declares
Kubernetes >=1.25.0-0. We rendered for 1.37.4 and ran v3.6.7 on K3s
1.37.4+k3s1. Both [image indexes](../../bootstrap/argocd/values.yaml)
include Linux ARM64. One controller, server, repo server and Redis request
225m CPU and 512Mi memory together. Dex and notifications are disabled.
The chart renders ApplicationSet with zero replicas. No generators run.
Extra replicas would share the same 4 CPU, 8 GiB VM failure domain.

The [Nginx Kustomization](../../applications/nginx/) owns the Deployment,
Service and HTTP Ingress. Keep the route beside its namespaced backend
and share K3s Traefik with the Helm-managed Argo CD TCP route. The operator
owns [namespace governance](../../environments/local/platform-lab/)
because storage and diagnostics share the budget. Removing Nginx should
leave that budget and the namespace intact. This requires a separate
review and apply when policies change.
[Annotation tracking](https://argo-cd.readthedocs.io/en/stable/user-guide/resource_tracking/)
preserves the existing instance label and selectors. The
[project](../../environments/local/projects/lab.yaml) permits one repository,
one local namespace and three namespaced kinds. The chart restricts cluster
reads. The [local bindings](../../environments/local/platform-lab/access.yaml) allow the UI
to view lab resources and the controller to create, patch or update the
three kinds there. No workload delete permission is granted. Treat access
to the Argo control namespace and protected Git branch as privileged.

At onboarding the namespace was empty, with no Helm application release,
PV or PVC to adopt. The original Application managed five resources. The
[handover](../runbooks/migrations.md#move-an-existing-nginx-application) removes
tracking from both policies without deleting them. Preserve the original
labels for selector compatibility. The old namespace exclusion patch is
unnecessary when the source contains only application objects. K3s retains its
three networking releases. Helm retains Argo CD. The storage StatefulSet,
diagnostic clients and security exercises have independent data or cleanup
requirements and remain manual. Avoid Helm and Argo CD writing the same
object. See [migration and recovery](../runbooks/argocd.md#ownership-and-recovery).

Git owns the replica count today. Before introducing an HPA, plan the
handover of `spec.replicas` and remove the fixed count once safe. Where
another controller must own a declared field, review a narrowly scoped
`ignoreDifferences` rule with `RespectIgnoreDifferences=true` for sync.
Update the CI guard explicitly and test both drift and a new revision.
Avoid ignoring entire resources. Shared-resource detection only detects
other Argo CD Applications, so review Helm and controller ownership separately.

## Monitoring ownership

Use a [separate project](../../environments/local/projects/monitoring.yaml)
and a [two-source Application](../../environments/local/applications/monitoring.yaml).
The first source pins the upstream chart. The second supplies local values and
routes from main. This preserves the Nginx permissions and keeps the upstream
chart out of our Git tree. CI checks the archive hash. At runtime Argo CD
trusts the upstream HTTPS repository to keep the pinned version immutable.

Keep cluster administration in the [reviewed bootstrap](../runbooks/monitoring.md).
Letting a chart write ClusterRoleBindings or CRDs on each sync would expand
its authority beyond monitoring. The cost is a separate CRD and RBAC review
on upgrade. Argo CD writes the namespaced desired state. Prometheus Operator
builds configuration and StatefulSets. Protect this source like administrator
code because a pod template can mount credentials or host paths even without
direct API read access to Secrets. No second Helm release owns these objects.

Keep [Grafana settings and dashboards](../../observability/grafana/) together.
The monitoring Application passes stack values first and the Grafana
subchart overrides second. This lets operators find the data sources,
correlation links and dashboards in one place while preserving a single
owner for the Deployment and Service. Grafana chart upgrades remain tied
to the stack. The existing claim and administrator Secret stay outside
the Application.

Grafana reads [dashboard files](../runbooks/monitoring.md#grafana-dashboards)
from named ConfigMaps mounted by kubelet. The chart supplies upstream JSON
and Kustomize packages both project dashboards from the existing Git source. Explicit
mounts avoid a watcher with API access and another always-running container.
The trade-off is reviewing ConfigMap names and dashboard UIDs at chart upgrades.

Use the existing Secret-backed Alertmanager configuration. The bootstrap
operator stages an immutable, content-named Secret from the reviewed
[routing file](../../observability/prometheus/alertmanager.yaml). Argo CD
reconciles its reference and the PrometheusRule. This keeps Secret access
and AlertmanagerConfig writes outside the workload controller. A routing
change needs a [pre-merge staging step](../runbooks/reliability.md#change-routing-safely).
The previous Secret remains available for rollback. Rules alone require no staging.

## Logging ownership

Use a [dedicated logging project](../../environments/local/projects/logging.yaml)
for [monolithic Loki](https://grafana.com/docs/loki/latest/setup/install/helm/install-monolithic/)
and [Alloy](https://grafana.com/docs/alloy/latest/set-up/install/kubernetes/).
Loki needs StatefulSet writes. Adding those to the monitoring writer would
also cover Prometheus and Alertmanager, which belong to the Operator.
Two Applications let us verify the receiver before enabling the senders.
Both self-heal from main without pruning or cascading finalizers.

Keep namespace, writer, policies and private node directories operator-owned.
Use no extra cluster permissions. Restrict unauthenticated, single-tenant
Loki to the local trust boundary. NetworkPolicy permits Alloy, Grafana and
Prometheus on 3100 and Prometheus to Alloy on 12345, plus DNS and internal
Loki gRPC. This controls peers and ports, not HTTP paths. Treat these clients
and Grafana access as trusted. Multi-tenant use needs authentication and
authorization at the API boundary. See [operations](../runbooks/logging.md).

## Tracing ownership

Use the upstream [single-binary Tempo chart](https://github.com/grafana-community/helm-charts/tree/main/charts/tempo)
in monitoring. The [Tempo AppProject](../../environments/local/projects/tempo.yaml)
accepts only this chart repository and project Git, with four permitted
kinds. Keep policy, monitoring and data sources with the monitoring
Application. Alloy remains the only collector. The [K3s override](../../environments/local/traefik.yaml)
belongs to the operator because the packaged Helm controller owns Traefik.
No application controller needs write access to kube-system.

This adds a narrow exception to the StatefulSet boundary above. Kubernetes
cannot restrict create by resource name. Argo CD can create StatefulSets in
monitoring but can only patch or update the one named tempo. It cannot
delete claims or edit the Operator's StatefulSets. Restrict edits to the
Application, projects and Git sources accordingly. The chart hash is checked
in CI, the image digest at pull time. Keep self-heal enabled and pruning
and cascading deletion disabled. See [bootstrap and recovery](../runbooks/tracing.md).

## Protect application credentials

Use the [upstream Sealed Secrets chart](https://github.com/bitnami/sealed-secrets/blob/v0.41.2/README.md)
in a dedicated restricted namespace. Operators own schema, identity, ingress
policy and permissions. Argo CD renders the [pinned chart](../../environments/local/applications/sealed-secrets.yaml)
with [local values](../../platform/sealed-secrets/values.yaml). Its project
admits only Deployments and Services. Keep write access to the source and
project tightly reviewed. Anyone able to change controller code or deploy a Pod
under its identity could extract every key.

The intended flow is operator → strict ciphertext in Git → consumer Application
→ SealedSecret → controller → Kubernetes Secret → workload. Git can carry
encrypted desired state without a CI decryption key. The controller still
depends on recoverable private keys and the cluster still holds usable
credentials. External Secrets Operator would fetch values from a separate
provider. AWS Secrets Manager provides managed storage and rotation integrations
with IAM and usage charges. Vault can issue leased credentials and requires
its own secure availability and recovery design. None is required for this lab.
See [operations and recovery](../runbooks/sealed-secrets.md).
