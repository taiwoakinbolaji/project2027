# Security basics on project2027

For cluster-independent scans go to [vulnerability management](#vulnerability-management).
For a fully configured lab use the [private review](#private-production-readiness-review).

Work in one macOS zsh terminal from the checkout root. Run
[Select the target](workload-basics.md#select-the-target) first. It defines
`lab_api`, `workload`, `client`, `governance` and `lesson`. Require `colima-project2027`,
`~/.kube/project2027.yaml`, `k3d-project2027` and three Ready nodes.
Stop on unexpected results. Read [cleanup](#remove-the-scratch-lab) first.

```sh
set -o pipefail
security=tests/kubernetes/security-basics
scratch() { lab_api --namespace=security-lab "$@"; }
lab_api get namespace --show-labels
lab_api get networkpolicy,resourcequota,limitrange -A
```

The [files](../../tests/kubernetes/security-basics/) have separate lifetimes.
Never apply or delete this directory as a unit. Only `reader.yaml` targets
`platform-lab`. Everything else uses a new `security-lab`. No Service,
Ingress, external traffic, token generation or infrastructure changes
are needed. The two labs can run independently.

## Private production readiness review

Use a trusted Apple Silicon Mac with FileVault, the completed
[infrastructure setup](infrastructure-setup.md), an unlocked login
Keychain and existing monitoring credentials. No extra packages are
needed. This uses the backup runner's Python 3 standard library baseline,
the local clients and the existing lab identities. See
[ADR 0008](../decisions/0008-private-readiness.md) for the benchmark version
and why the assessment runs on the operator host.

From the checkout root in a dedicated zsh session run the following.
The initial validation refreshes the local scan and checks the same GitOps
inputs as CI. Allow time for registry downloads. For routine reassessment
reuse only a current scan of the same checkout. Check its timestamp and
database date. Revalidate after any change to images or dependencies.

```sh
set -eo pipefail
set +x
umask 077
export KUBECONFIG="$HOME/.kube/project2027.yaml"
export DOCKER_CONTEXT=colima-project2027
test "$(kubectl config current-context)" = k3d-project2027
make status
make validate
make production-readiness
```

The command prints only the location of a fresh private directory under
`~/.config/project2027/assessments/`. Substitute its basename below.
Inspect both files locally. Keep them off Git, public artifacts, chat,
shared terminals and support bundles. Report names and subjects can reveal
access relationships even without credentials. Keep prior evidence while
an incident or review is open. No automatic upload, expiry or overwrite.

```sh
review="$HOME/.config/project2027/assessments/review-REPLACE"
stat -f '%Lp %N' "$review" "$review"/{report.md,readiness.json}
jq -e '(.cis.controls | length)==126 and
  (.cis.counts | [.[]] | add)==126 and
  (.decision=="NO-GO" or .decision=="REVIEW REQUIRED")' "$review/readiness.json"
less "$review/report.md"
```

Expect 0700 on the directory, 0600 on both files and true for the
completeness check. Zero exit means collection completed. Check the
decision, P0 issues, failed health checks and all manual reviews.
Unresolved critical findings block promotion even when a lab-specific
CI gate passed. A package match needs applicability review. Compare with
the [existing remediation queue](#remediation-queue). No live approval,
restart, configuration change or compliance certificate follows the run.

### Evidence and limits

* The operator runs the existing status checks before reading Docker and
  the API. The collector selects Linux ARM64 K3s, the three expected nodes,
  the dedicated client and loopback API. It reads limited metadata through
  Docker exec, current-launch flags from at most 20,000 log lines, kubelet
  configz via the authenticated node proxy, and capacity and process counts
  via Colima SSH. No new mounts, workload identities or packages.
  Docker, node proxy, Pod exec and impersonation are sensitive privileges.
  Never grant them to a CI runner. Raw responses stay in process memory.
* The JSON contains an ordered K3s guide crosswalk. PASS and FAIL concern
  the stated test. WARN needs evidence or manual judgment. NA identifies
  absent architecture such as static control plane manifests, Windows or
  etcd. INFO is reserved for context. Evaluate the SQLite parent directories,
  owner, token, encryption state and node trust independently. Explicit
  settings and observed UIDs differ from missing values. Absence of an
  admission plugin does not exclude an equivalent custom control.
* Compare the role inventory, flagged rules, binding scopes and active
  containers with [effective access](#workload-identity-audit). The
  existing audit uses non-persistent authorization reviews. Role names
  beginning with `-/` are cluster scoped. A namespaced binding still limits
  a referenced ClusterRole. Check aggregation, delegated authority and
  resource names before proposing changes. Preserve tested break-glass
  access. See [Kubernetes RBAC guidance](https://kubernetes.io/docs/concepts/security/rbac-good-practices/).
* Network evidence includes live selectors, both directions, kernel rule
  presence and one [fresh connection test](#fresh-connection-checks) from
  the existing application. A reachable Nginx control, DNS, ready endpoints
  and successful routed Grafana health must accompany the direct connection
  failure. This cannot establish all-path isolation. Review the
  [flow matrix](../architecture/kubernetes-cluster.md#network-isolation-and-required-flows)
  and [host networking caveats](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
  before proposing default deny. No temporary client is created.
* Inspect placement, workloads, volume permissions, requests and limits
  alongside [shared capacity](../architecture/kubernetes-cluster.md#count-the-shared-vm-once).
  Init, sidecar and host agent exceptions need workload-specific review.
  A populated dashboard, heartbeat, active sensor process or audit flag
  alone cannot demonstrate notification delivery or protected event retention.
  The review sends no test messages. It runs `make audit-status` and
  `make security-status` even if the optional pilot is absent. A gap
  remains visible in the private report. The review records launch
  limits, kernel activity and drops over five minutes and attributed
  Nginx identity notices over one hour. Missing counters are unknown.
  The assessment checks both pilot accounts for unexpected container
  overrides and compares their declared image digests with the local scan.
  A quiet workload can have no notices. Only the separate approved
  [security test](security-events.md#investigation) generates a new notice.
  The read-only network checks themselves produce API exec events.
  Compare live checks with the [rollout record](security-events.md#pilot-evidence-on-2-january-2027).
* The collector lists Restic snapshots and reads historical status.
  It neither captures nor restores. Confirm the snapshot ID and measured
  test scope in the [recovery record](disaster-recovery.md#verification-record).
  A new [encryption configuration](https://docs.k3s.io/security/secrets-encryption)
  needs a server restart and recovery of matching provider material. The current
  backup path stops if that boundary changes. Extend and test it before
  enabling encryption. Audit policy flags and admission changes also need
  an approved server maintenance window. Kubelet changes require a separate
  node plan. Do not apply host hardening scripts to the shared kernel.

### Reassessment and recovery

`make validate-readiness` exercises synthetic evidence without the cluster.
`make validate-kubernetes` verifies the rendered application's rolling
strategy, probes and resource fields. Both run through the existing
manifest checks on push, pull request, weekly and manual workflows. Use
the private live target after an approved rollout. Compare results with
the previous dated report before closing a finding.

If collection stops, use the reported phase. Check `make status` and
`kubectl get nodes` for target or version drift, then the relevant
`make rbac-audit`, `make monitoring-targets`, `make logging-status`,
`make tracing-status`, `make security-status`, `make verify-https` or `make backup-list` locally.
For missing startup history record WARN and wait for the next planned
restart. Do not restart for evidence alone. Check FileVault and private
directory ownership before retrying storage failures. Keep raw logs private.
Ignore incomplete directories and rerun to a new one. Close the dedicated
shell to restore previous context selections. The assessment needs no
cluster rollback. Revert tooling through review and preserve private evidence.

The local January 2027 verification exercised the offline tests, live
collection, path controls, access reviews and private report checks.
No policy changes, external delivery, full recovery drill or control plane
restart were tested as part of this review.

## Inspect the security boundary

```sh
lab_api get sa -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,AUTOMOUNT:.automountServiceAccountToken'
lab_api get roles,rolebindings -A
lab_api get clusterroles,clusterrolebindings
lab_api get clusterrolebindings -o json |
  jq -r '.items[] | select(.roleRef.name=="cluster-admin") | .metadata.name'
lab_api get pods -A -o json | jq '.items[] | {
  pod:.metadata.name,account:.spec.serviceAccountName,auto:.spec.automountServiceAccountToken,
  projected:any(.spec.volumes[]?.projected.sources[]?;has("serviceAccountToken")),
  podSecurity:.spec.securityContext,containers:[.spec.containers[].securityContext]}'
node_check() { docker --context colima-project2027 "$@"; }
for node in k3d-project2027-server-0 k3d-project2027-agent-{0,1}; do
  echo "$node"
  node_check logs "$node" 2>&1 | grep -o 'Starting network policy controller' | sort -u
  node_check exec "$node" iptables -S FORWARD | grep KUBE-ROUTER
done
node_check exec k3d-project2027-server-0 k3s secrets-encrypt status 2>/dev/null |
  grep '^Encryption Status:'
```

Compare the bindings, token projections, controller startup, forwarding
hooks and encryption flag with the [observed baseline](../architecture/kubernetes-cluster.md#security-boundaries).
An unset field inherits defaults. Missing namespace labels do not tell
you which admission defaults apply. Missing startup lines may mean rotated logs.
If hooks are missing, stop before testing traffic. Never print raw logs,
token files, Secret payloads or kubeconfig contents.

## Workload identity audit

From a complete installation run `make rbac-audit` at the checkout root.
No scratch lab or reader grant is needed. It uses the dedicated configuration,
runs `make status`, lists identities, bindings, sensitive rules and Pod token
mounts, then requests non-persistent authorisation reviews. It needs the
existing privileged operator for impersonation. Keep this separate from CI.
Run the opening target selection for the individual commands below.

Read the output in order. Match the account's namespace and name to each
binding subject. A RoleBinding grants rights only in its own namespace,
even when it references a ClusterRole. A ClusterRoleBinding applies across
the cluster. Follow every binding, including group subjects. RBAC grants
add together. A rule flag alone does not indicate who can exercise it.

### Verified inventory

On 2 January 2027 the K3s v1.37.4 lab with the pilot had **77 ServiceAccounts,
28 Roles, 33 RoleBindings, 94 ClusterRoles and 79 ClusterRoleBindings**.
Counts change when running manual labs. The earlier four-file bootstrap
comparison covered 28 matching roles and bindings before certificate onboarding.

| Namespace | Accounts | Roles / bindings | Primary owner |
| --- | ---: | ---: | --- |
| kube-system | 48 | 6 / 8 | Kubernetes control loops, K3s add-ons and installers |
| kube-public | 1 | 1 / 1 | Bootstrap signer |
| default, kube-node-lease | 1 each | 0 / 0 each | Built-in default accounts |
| argocd | 6 | 7 / 7 | Operator-installed Helm release, Redis hook and certificate access |
| monitoring | 8 | 5 / 6 | GitOps charts, operator bootstrap, certificates and sealed target |
| logging | 5 | 1 / 1 | Loki, Alloy, manual pilot and bootstrap writer |
| cert-manager | 4 | 5 / 5 | [Certificate bootstrap](tls.md#bootstrap-and-sync) |
| platform-lab | 1 | 1 / 2 | Bootstrap Nginx writer and viewer |
| sealed-secrets | 2 | 2 / 3 | Operator bootstrap |

In this table of effective access, a named role has a same-name binding
unless specified. Each identity also receives ordinary authenticated and
ServiceAccount group grants such as discovery. “None” means no dedicated
resource grant. The chart owns its accounts unless the row says otherwise.

| Component and account | API need and verified scope |
| --- | --- |
| Argo CD application controller, `argocd-application-controller` | Same-name Role for local config, Secrets, GitOps objects and events. Same-name ClusterRole watches approved kinds across namespaces. Bootstrap Roles `argocd-lab-writer`, `monitoring-writer`, `logging-writer` and `sealed-secrets-writer` allow namespaced writes without delete. |
| UI/API, `argocd-server` | Same-name Role manages Argo objects, Secrets and config in argocd. Same-name ClusterRole reads namespaces. `argocd-lab-viewer` binds built-in `view` in platform-lab only. |
| `argocd-repo-server`, Redis on argocd/default | No API token. Repo server's same-name Role is empty. Redis has no dedicated grant. |
| `argocd-redis-secret-init`, `argocd-applicationset-controller` | Helm hook can get argocd-redis and create Secrets locally. ApplicationSet has namespace config, Secret reads and Application writes, but zero replicas and no sets. Same-name Roles. No running Pod for either. |
| Traefik, kube-system/traefik | K3s chart's `traefik-kube-system` ClusterRole discovers routes, Services, EndpointSlices, TLS and middleware credentials and updates Ingress status. See risk below. |
| Prometheus Operator, `lab-operator` | Same-name Role reconciles monitoring resources, generated config and Secrets, Services, EndpointSlices and StatefulSets in monitoring. `project2027-monitoring-operator` reads nodes, namespaces and storage class metadata. |
| Prometheus, `lab-prometheus` | `project2027-prometheus` discovers nodes, Pods, Services and EndpointSlices and reads metrics. Verified metrics allowed and node proxy denied. |
| Node Exporter, `node-metrics` | Project account from [targets](../../observability/prometheus/resources/targets.yaml). Proxy needs TokenReview and SubjectAccessReview creation through `project2027-node-metrics`. These APIs verify callers, they do not mint tokens. |
| `monitoring-kube-state-metrics` | `project2027-kube-state-metrics` lists and watches selected core and apps resources, including volume metadata, for the enabled collectors. |
| `monitoring-grafana`, `lab-alertmanager`, `tempo` | None. Mounted configuration, provisioned dashboards and network endpoints suffice. Operator generates Alertmanager Pods. |
| logging/alloy, logging/loki | None. Alloy tails mounted node files and receives OTLP. Loki uses local storage. Limit host mounts independently of API access. |
| logging/audit-reader, logging/falco-pilot | No API token or dedicated role. Check Secret listing, Pod creation and node proxy denials. Node socket authority remains separate from Kubernetes RBAC. |
| sealed-secrets/sealed-secrets | Bootstrap account. `sealing-keys` reads/lists/creates registry Secrets. `sealed-metrics-auth` gets/updates only monitoring/metrics-auth. Two `sealed-reconciler` RoleBindings use `project2027-sealed-reconciler` for encrypted resources, status and events. Cluster binding `project2027-sealed-secrets` gets only the monitoring Namespace. |
| Nginx on platform-lab/default | None. Two replicas have automount disabled. The optional [reader](#grant-only-pod-reads) is absent. Never grant its role to default. |

Other K3s system identities remain upstream-owned. CoreDNS uses
`system:coredns` to watch discovery data. Metrics Server uses
`system:metrics-server` for nodes and metrics, `system:auth-delegator` for
review APIs and the kube-system authentication reader. The provisioner uses
`local-path-provisioner-bind` to bind `local-path-provisioner-role` to
`local-path-provisioner-service-account` for volumes and helper Pods.
ServiceLB runs as `svclb` without an API projection. Recheck system grants
against the installed K3s version before upgrades.

The two uses of default are separate identities in different namespaces.
No unrelated running Pods share a privileged account. No extra account
would reduce current API access for Nginx or Redis. Revisit before adding
an API client, an IAM association or identity-specific policy.

Of 77 accounts, 54 inherited automount, 14 enabled and 9 disabled it.
16 of 32 running Pods had a projected token mounted in a standard container.
The original baseline projections requested
3,607 seconds with audience omitted (API default). The issued expiry can differ from that request. No tokens were opened
and metadata filtering found no legacy token Secrets. A completed installer Pod also had
a projection in its spec. See [authentication and rotation](../architecture/kubernetes-cluster.md#security-boundaries).
Node Exporter shares its projection with the proxy. Prometheus shares
with both reloaders. Evaluate container-specific mounts in a supported
chart upgrade before removing access required by other containers.

### GitOps authority

1. [Argo CD RBAC](https://argo-cd.readthedocs.io/en/stable/operator-manual/rbac/)
   governs user operations such as sync. Local admin remains enabled, anonymous
   access and web exec disabled. No Dex, custom policy rows, default role,
   additional configured accounts or project roles were observed. Protect the
   [bootstrap login](argocd.md#sign-in). No human login change was tested.
2. [AppProjects](../../environments/local/projects/) restrict source and target.
   All seven local projects use the project Git repository and only the in-cluster server.
   `project2027` allows three Nginx kinds in platform-lab. `monitoring` adds
   Prometheus Community and 14 kinds in monitoring. `logging` adds Grafana
   and Grafana Community repositories and five kinds in logging. `tempo`
   adds Grafana Community and four kinds in monitoring. `sealed-secrets`
   adds Bitnami and only Service and Deployment in sealed-secrets. No cluster
   kinds allowed. The two [certificate projects](tls.md#trust-boundaries)
   separate controller workloads from leaf resources. Of nine
   [Applications](../../environments/local/applications/), six use auto-sync
   and self-healing with pruning off. The two certificate Applications and
   `security-events` require manual sync. The [default project](https://argo-cd.readthedocs.io/en/stable/user-guide/projects/)
   still allows wildcard sources, destinations and cluster kinds. No Application
   uses it. Restrict its use during onboarding and review lockdown separately.
3. Kubernetes enforces the controller's own grants. Projects do not constrain
   an independent API request using its identity. Approval of a workload
   template is sensitive even if its writer cannot read Secrets directly.

### Verify decisions and investigate risk

The [live review matrix](../../scripts/rbac-audit.sh) checked 71 decisions
with the pilot. 17 required operations succeeded, 51 restrictions held
and three reviews covered Traefik and cert-manager. Six denials apply
specifically to the two security accounts. A warning requires review even on exit 0.
A missing account, failed review or unexpected decision fails the command.
These are point checks. A passing review does not simulate admission,
prove a successful reconciliation or exhaust every resource name.

```sh
lab_api auth whoami -o json | jq '.status.userInfo | {username,groups}'
lab_api get clusterroles -o json | jq -r '.items[] |
  select(.aggregationRule or any(.metadata.labels // {} | keys[]; contains("aggregate-to-"))) |
  .metadata.name'
lab_api get rolebinding sealed-metrics-auth -n monitoring -o json | jq '{roleRef,subjects}'
lab_api get role sealed-metrics-auth -n monitoring -o json | jq '.rules'
sealer_can() {
  lab_api --as=system:serviceaccount:sealed-secrets:sealed-secrets \
    --as-group=system:authenticated --as-group=system:serviceaccounts \
    --as-group=system:serviceaccounts:sealed-secrets auth can-i -n monitoring "$@"
}
sealer_can update secrets/metrics-auth
sealer_can get secrets/grafana-admin
```

Expect the dedicated certificate administrator, then the aggregated
`admin`, `edit` and `view` roles and their contributors including the
metrics reader. The binding connects the controller to a named get/update
rule. Expect `yes` then `no` (exit 1). Impersonation includes the normal
groups and checks authorisation without performing those operations.
Stop on a client error. Never grant impersonation just to run this lesson.

| Severity | Evidence and decision |
| --- | --- |
| High | Traefik can list Secrets in sealed-secrets. List and watch can disclose contents. Restricting provider watches alone cannot remove that grant. Review K3s chart support for namespace-specific bindings, preserve cluster discovery and test all TLS, auth and routing paths with rollback approval first. |
| High | Four cluster-admin bindings cover system:masters and three K3s Helm accounts (`helm-gateway-api-crd`, `helm-traefik`, `helm-traefik-crd`). Jobs succeeded but bindings persist. No project binding to cluster-admin. Protect kube-system job creation, chart inputs and the operator certificate. Leave system ownership intact. |
| High | Argo CD server and controller can change GitOps objects. The Operator manages monitoring Secrets. Pod or template writers can indirectly consume mounted Secrets, select powerful accounts or request host access subject to admission. Review all six sources, protected branches, bootstrap and mount changes. Keep platform namespaces isolated. |
| High | No project wildcard grants found. Eleven upstream ClusterRoles contain wildcards, including K3s cloud controller node/DaemonSet operations and local-path provisioner Pod, endpoint and PV operations. The aggregation controller has escalate for its job. Protect aggregation labels and Kubernetes-managed bindings. Never copy these rules into a workload. |
| Medium | Idle ApplicationSet authority, permissive unused default project and shared Pod token mounts increase exposure. Review retirement or isolation on the next approved upgrade. Preserve the current release and recovery path. |

The controller was denied representative binding, escalation, impersonation,
token minting, webhook and RBAC writes. Project roles also exclude exec,
attach, port forwarding, ephemeral containers and nodes/proxy. Those
permissions can expose running processes, internal listeners or the kubelet.
See [Kubernetes RBAC risks](https://kubernetes.io/docs/concepts/security/rbac-good-practices/).
Check the subject and all bindings before concluding that a grant is unused.

### Failure evidence and recovery

Run `make monitoring-targets`, `make logging-status`, `make tracing-status`
and `make credentials-status`. Require full scrape coverage, Alertmanager
discovery, three Grafana data sources, recent logs and traces, and successful
sealed validation. In Grafana Explore run these separately against Prometheus.

```promql
sum by (code) (increase(apiserver_request_total{code=~"401|403"}[1h]))
sum by (phase) (increase(argocd_app_sync_total[1h]))
min by (job) (sealed_secrets_controller_condition_info{job="monitoring/sealed-secrets",condition="Synced"})
```

A 401 suggests failed authentication. Check context, certificate, clock,
audience and projection. For 403 inspect the verb, API group, subresource,
namespace, binding and name. A normal negative access review can itself
return HTTP success. Inspect Argo conditions and the sealed condition
before attributing a sync failure to RBAC. In Loki use counts only.

```logql
sum by (namespace) (count_over_time({namespace=~".+"} |~ "(?i)forbidden|unauthorized|permission denied|cannot (list|watch)|invalid bearer token" [1h]))
```

At review the preceding hour showed zero 403 increase, no 401 series,
no matching log counts and a Synced condition of 1. No recent Kubernetes
Event matched denial terms. Six latest GitOps operations succeeded.
Absence of a series is inconclusive. Alloy sanitises messages and replaces
sealing logs with a fixed marker. That baseline predates the
[metadata audit rollout](security-events.md). The general Pod selector
above excludes security streams. Run `make security-status` and use
the separate audit queries for API denials.

For denied sync check the three [authority layers](#gitops-authority).
Compare `lab_api diff -f environments/local/monitoring/access.yaml` for
monitoring drift (0 unchanged, 1 differences, greater than 1 error).
Use the owning access file for other namespaces. Diff can submit non-persistent
dry-run requests. Inspect changes before seeking approval. Restore bootstrap
grants from reviewed Git before dependent workloads. Restore Helm-owned
grants through [Argo CD recovery](argocd.md#upgrade-and-troubleshoot).
For lost operator access use [dedicated kubeconfig recovery](k3d.md#persistent-access).
Preserve working administrator sessions and backups. Never add cluster-admin
to resolve a single denial.

`make validate` and the required Kubernetes schemas job apply the
[offline policy](../../scripts/check-rbac.rb) to bootstrap and rendered
bundles. The explicit exceptions are the component grants above and built-in
view in platform-lab. A new identity needs review of subject, binding,
resource, token and effective checks together. The policy is a regression
check. Admission is a separate API server decision. Roll back this audit via a reviewed Git
revert, rerun validation and compare live access. It changes no grants.

## Platform Pod security

Use the [dedicated lab helpers](workload-basics.md#select-the-target) from
the checkout root. This assessment requires no scratch namespace or test
deployment. For level definitions and mode behaviour see
[Pod Security Standards](#compare-pod-security-standards).

```sh
make validate
make pod-security
```

The first command checks declared policy against the Kubernetes minor in
the K3s image, the pinned chart renders and project manifests without a
cluster. [Container checks](../../scripts/pod-security.rb) share the RBAC
validator's Pod traversal, including init containers, sidecars, ephemeral
containers and job templates. They constrain node access by workload,
mount, container and port. Prometheus and Alertmanager CRs supply Pod
defaults. Verify the Operator's generated containers on the live cluster.

The second command identifies the lab, shows active policy labels, then
prints templates and Pods with UID:GID, privilege, escalation, root filesystem,
seccomp, capabilities, host namespaces, ports and node mounts. A dash means
unspecified. `spec=` denotes requested IDs when runtime IDs were unavailable.
Check the [identity audit](#workload-identity-audit) for mounted tokens.
The final stage [previews enforcement](https://kubernetes.io/docs/tasks/configure-pod-container/enforce-standards-namespace-labels/)
with server dry-runs. It requires namespace update permission and persists
nothing. Warnings describe **existing Pods**. They cannot validate a future
hook, an idle controller or an image's filesystem behaviour.

### Policy and compatibility

On 1 January 2027, K3s v1.37.4 used containerd 2.3.8-k3s1 on ARM64.
Before rollout only `sealed-secrets` had an enforce label (Restricted, implicit latest).
The other namespaces had no PSA labels. The table describes the verified
v1.37 rollout and subsequent additions. Managed namespaces have Restricted warn and audit.
Privileged admits all assessed templates under PSA. Neither an unlabeled
namespace nor a Pod in it automatically has privileged container mode.

| Namespace | Baseline / Restricted assessment | Enforcement decision |
| --- | --- | --- |
| [platform-lab](../../environments/local/namespaces/platform-lab/namespace.yaml) | Both compatible for Nginx. Manual BusyBox specs passed offline checks. | Restricted. Check all retained exercises first. |
| [sealed-secrets](../../environments/local/sealed-secrets/namespace.yaml) | Restricted already active. Direct Pod dry-runs confirmed admission and rejection. | Keep Restricted and pin its minor. |
| [argocd](../../environments/local/namespaces/argocd/namespace.yaml) | Running Pods passed both previews. All six chart Pod templates passed a Restricted dry-run using the sealed namespace's default account with token injection off. | Baseline first. Review the next real install, Redis hook and upgrade before promoting. |
| [monitoring](../../environments/local/monitoring/namespace.yaml) | Node Exporter prevents both levels. Other current Pods had no reported violations. | Warning and audit only. |
| [logging](../../environments/local/logging/namespace.yaml) | Alloy and both security agents require host mounts. Loki is compatible. | Warning and audit only. |
| [cert-manager](../../environments/local/cert-manager/namespace.yaml) | Controller workloads use the reviewed security contexts. | Restricted. |
| kube-system | ServiceLB prevents Baseline and Restricted. CoreDNS, local-path and metrics-server also fail Restricted. | Preserve K3s policy. Do not change it for this lab. |
| default, kube-public, kube-node-lease | No workload sample. | Leave system and unused namespaces alone. |

Mixed namespaces need the original permissive admission default for now.
Their warnings do not stop an unsafe Pod. Keep writer access narrow.
A dedicated agent namespace could allow stricter enforcement around the
other services. Moving agents changes discovery, RBAC, network rules and
GitOps ownership. Require a separate approved migration. Never exempt
all DaemonSets or trust a workload merely because of its name.

In the original pre-certificate rollout, direct server dry-runs accepted compliant Pods in all
three enforced namespaces. Restricted rejected privilege escalation in
platform-lab and sealed-secrets. Baseline rejected host IPC in argocd.
All 16 platform controller templates passed Pod admission, including
StatefulSet templates tested with their ordinal-zero claim references.
Only Node Exporter and Alloy triggered Restricted warnings. The three
proxy processes had read-only roots, and all 27 scrape targets were up.
Recheck on upgrades. Verify audit delivery separately.

### Container and filesystem review

The post-pilot inventory covered 16 Deployments, five StatefulSets and five DaemonSets.
Of 40 running container processes across 32 Pods, none used privileged
container mode. Nine ran as UID 0 including both security agents. No Pod used host PID
or IPC. The outer K3d node containers themselves are privileged Docker
containers sharing one Colima kernel. Node access is consequential even
when the inner process is non-root.

[Pod security context](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/)
sets defaults. Container overrides take precedence for shared fields.
`runAsUser` selects the process UID, `runAsGroup` its primary GID and
`fsGroup` an extra group for supported volumes. GID 0 may allow sensitive
group reads even with a nonzero UID. Check actual IDs before pinning chart
defaults. See [field explanations](#reuse-hardened-pod-specs) for why the lab
drops capabilities, prevents privilege gain and separates writable mounts.

| Owner and component | Observed need, impact and mitigation |
| --- | --- |
| GitOps Nginx | 101:101, [bounded scratch](workload-basics.md#what-the-manifests-teach) for PID and cache. No host access. The manual client and storage demo use 65534:65534. |
| Helm Argo CD | Server, application controller, repo server and copyutil use 999:999. Redis uses 999:1000. Read-only roots with chart scratch for home, temporary files, GPG, Helm and plugin sockets where needed. ApplicationSet is scaled to zero. Hook security is render evidence only. |
| GitOps Sealed Secrets | Controller 1001:0, read-only root and temporary directory. Preserve key access via its scoped API identity. No host mount. |
| GitOps monitoring | Operator and kube-state-metrics 65534:65534. Prometheus, Alertmanager and their init/sidecar reloaders 1000:2000. Read-only roots. Reloaders write generated config to shared scratch. Prometheus has a claim, Alertmanager uses ephemeral state. |
| GitOps Grafana, Loki, Tempo | 472:472, 10001:10001 and 10001:10001 respectively. Read-only roots. Grafana needs temporary and search directories plus its data claim. Loki needs temporary space and its claim. Tempo writes to its claim. Measure scratch use before adding caps that could interrupt startup or ingestion. |
| GitOps Node Exporter | 65534:65534. Node interface metrics require host networking. The proxy uses 9100 and health port 8888, with loopback probes to the exporter on 8100. Host networking increases listener exposure. The exporter reads node /proc, /sys and / via read-only mounts. Root uses HostToContainer propagation. No host PID. Narrower collectors can lose filesystem visibility. Keep TLS and delegated checks. |
| Manual security Application | The server Alloy reader runs as root with all capabilities dropped. The pilot uses the agent CRI socket, proc, BTF and four capabilities. Keep the [exact boundaries](security-events.md#pilot-boundary) and inspect actual placement. |
| GitOps Alloy | 473:0 reads root:root 0750 node log directories at /var/log/pods read-only. Only /var/lib/project2027-alloy (473:0, 0700) is writable for positions. Host logs can contain sensitive material. Retain filtering and limit mount scope. Changing GID or dropping the directory requires a verified alternative for permissions and resume offsets. |
| K3s Traefik and Helm installers | Traefik 65532:65532 uses /data and /tmp scratch, no host network. Retained Helm Pod reported 1000:1000. Installer templates drop ALL and use RuntimeDefault with writable cache and temporary mounts. Review packaged upgrades separately. |
| K3s ServiceLB for Traefik | Six root containers use NET_ADMIN, host ports 80/443 and net.ipv4.ip_forward for forwarding. Writable roots, broad effective capabilities and no seccomp filter. Protect host ports and system writer access. Removing these permissions can break ingress. |
| K3s local-path provisioner | Root with writable image, default capabilities, no explicit escalation restriction or filter. Node data operations are sensitive. Review provisioner and helper Pod compatibility separately before changing IDs or privileges. Preserve claims and backups. |
| K3s CoreDNS and metrics-server | CoreDNS 65532:65532 adds NET_BIND_SERVICE for DNS, drops lowercase `all` and lacks an explicit non-root requirement. Metrics Server 1000:0 has no explicit ALL drop. Both had read-only roots and no active seccomp filter. Evaluate supported packaged settings before a change affecting DNS or metrics. |

The four Bound local-path claim directories had owner 0, mode 2777 and
groups 472 (Grafana), 2000 (Prometheus) or 10001 (Loki and Tempo).
Setgid preserves group inheritance but does not exclude other writers.
Treat node access as privileged. Avoid recursive permission fixes on live
data. Verify a supported migration with backups before narrowing ownership.

```sh
lab_api get pvc -A
lab_api get pv -o json | jq -r '.items[] | select(.spec.storageClassName=="local-path") |
  [.spec.claimRef.name,.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0],
   (.spec.hostPath.path // .spec.local.path)] | @tsv' |
while read -r claim node dir; do
  case "$node" in
    k3d-project2027-agent-[01]|k3d-project2027-server-0)
      echo "$claim"
      docker --context colima-project2027 exec "$node" stat -c '%u:%g %a' -- "$dir" ;;
    *) echo "Unexpected node, stop"; break ;;
  esac
done
```

Check the expected claim names and Bound status first. The loop reads
directory metadata only. Compare with the Pod IDs, fsGroup and actual
application health. A writable volume remains writable with a read-only
image root. A Bound status alone cannot establish successful writes.

### Linux runtime evidence

```sh
colima ssh --profile project2027 -- cat /sys/kernel/security/lsm
docker --context colima-project2027 info --format '{{json .SecurityOptions}}'
docker --context colima-project2027 exec k3d-project2027-server-0 sh -ec '
  id=$(crictl ps --name kube-rbac-proxy -q | head -1)
  test -n "$id"
  pid=$(crictl inspect -o go-template --template "{{.info.pid}}" "$id")
  grep -E "^(Uid|Gid|CapEff|NoNewPrivs|Seccomp):" "/proc/$pid/status"
  cat "/proc/$pid/attr/current"
'
```

Colima kernel 6.8.0-117-generic listed AppArmor and no SELinux. Docker
advertised seccomp and AppArmor. The process check targets the proxy on
one node. Expect 65534, zero effective capabilities, NoNewPrivs 1 and
Seccomp 2 (filter mode). Across all three nodes 26 running containers
showed filter mode and nine system containers showed 0. The AppArmor
process labels were unconfined even though the VM supports AppArmor.
Do not assume outer Docker defaults protect inner Pods. No matching
custom policy was established. Leave AppArmor and SELinux profiles
unset pending runtime and node support tests. See [Linux kernel security](https://kubernetes.io/docs/concepts/security/linux-kernel-security-constraints/).

### Prove admission without running a Pod

With Restricted already active in sealed-secrets, submit the existing
client as a generated Pod in a **server dry-run only**. Never persist
a test Pod in this namespace. No token or Secret access is needed.

```sh
probe_spec() {
  ruby -rjson -ryaml -e '
    o=YAML.safe_load(File.read("tests/kubernetes/network-client.yaml"))
    o["metadata"]={"namespace"=>"sealed-secrets","generateName"=>"psa-check-"}
    puts o.to_json'
}
probe_spec | lab_api -n sealed-secrets create --dry-run=server --validate=strict -f - -o name
probe_spec | jq '.spec.containers[0].securityContext.allowPrivilegeEscalation=true' |
  lab_api -n sealed-secrets create --dry-run=server --validate=strict -f -
```

Expect a Pod name followed by a Forbidden response naming the Restricted
policy and privilege escalation. Both results were observed. A generic
RBAC denial or a warning alone does not prove policy enforcement.

### Rollout and rollback

Fresh installations use the namespace manifests before the workloads.
The Argo CD installer creates its namespace before the Redis hook only
if absent. On an existing installation, avoid replaying bootstrap files
to change labels. Some also contain storage, identity or network objects.
Namespace labels belong to the operator. Monitoring follows protected
main through Argo CD. Never run a separate Helm upgrade for Node Exporter.

After the RBAC and hardening changes reach main, verify the proxy first.
The [values](../../observability/prometheus/values.yaml) change just
the proxy image root. It reads mounted TLS material and configuration.
Expect one node at a time to miss scrapes briefly as the DaemonSet rolls.
Rendering and admission cannot prove the process needs no additional writes.

```sh
lab_api -n argocd get application monitoring -o json |
  jq '[.status.sync.status,.status.health.status,.status.sync.revisions]'
lab_api -n monitoring rollout status ds/monitoring-prometheus-node-exporter --timeout=5m
lab_api -n monitoring get pods -o json |
  jq -e '[.items[].spec.containers[]|select(.name=="kube-rbac-proxy")] |
    length==3 and all(.[]; .securityContext.readOnlyRootFilesystem==true)'
make monitoring-targets
make pod-security
```

Expect Synced, Healthy, the chart pin and merged Git revision, a completed
rollout and true. Require three Ready exporters, all targets up and three
nodes in each PromQL result from `count by(instance) (node_uname_info)`,
`count by(instance) (node_filesystem_size_bytes)` and
`count by(instance) (node_network_receive_bytes_total)`. Stop if any
are missing. Check [collection](monitoring.md#verify-collection) before
changing policy.

Preview the two stages from an up-to-date main in zsh. The helper reads
the first document and passes a namespace name and individual key=value
arguments to `kubectl label`. It refuses to overwrite conflicting labels.
The zsh array splits the selected fields at newlines.

**Avoid partial server-side apply for this transition.** In this lab,
switching a previously client-applied Namespace to a partial apply removed
omitted fields, including existing enforcement and protection annotations.
A different field manager and a successful dry-run did not prevent it.
Check the stored metadata after each phase.

```sh
set -o pipefail
psa_phase() {
  local phase=$1 mode=$2 file selected
  local -a args
  [[ "$phase" == observe || "$phase" == enforce ]] || return 1
  [[ "$mode" == server || "$mode" == none ]] || return 1
  for file in environments/local/{namespaces/{argocd,platform-lab},logging,monitoring,sealed-secrets}/namespace.yaml; do
    selected=$(ruby -ryaml -e '
      o = YAML.safe_load(File.read(ARGV.first))
      m = o.fetch("metadata")
      name = File.basename(File.dirname(ARGV.first))
      abort unless o["kind"] == "Namespace" && m.fetch("name") == name
      modes = ARGV.last == "observe" ? %w[warn audit] : %w[enforce]
      exit if modes == ["enforce"] && %w[monitoring logging].include?(name)
      puts name
      modes.each do |mode|
        key = "pod-security.kubernetes.io/" + mode
        [key, key+"-version"].each { |k| puts k+"="+m.fetch("labels").fetch(k) }
      end
    ' "$file" "$phase") || return 1
    [[ -n "$selected" ]] || continue
    args=("${(@f)selected}")
    lab_api label namespace "${args[@]}" --dry-run="$mode" -o name || return 1
  done
}
psa_phase observe server
psa_phase enforce server
```

Expect five observation previews and three enforcement previews. Both
were tested without persistence. Stop on field conflicts or unexpected
warnings. Compare existing labels before proceeding. Never overwrite a
stronger policy. A dry-run of a label change cannot enforce it on a later
Pod dry-run.

**Manual changes only after explicit approval.** Keep a record of the
previous labels from `make pod-security`. Verify the three protected
namespace annotations and pre-existing enforcement before and after
each stage. This check displays no credential or annotation payload.

```sh
check_protection() {
  lab_api get ns logging monitoring sealed-secrets -o json |
    jq -e '(.items | length)==3 and all(.items[];
      .metadata.annotations["argocd.argoproj.io/sync-options"]=="Prune=false,Delete=false" and
      (.metadata.name!="sealed-secrets" or .metadata.labels["pod-security.kubernetes.io/enforce"]=="restricted"))'
}
check_protection && psa_phase observe none && check_protection
make pod-security
```

Expect true on both sides of the five names. Review caller warnings and
test replacement templates before enabling enforcement. Stop on any other
result. For an authorised repair of missing protections use
`lab_api label namespace sealed-secrets pod-security.kubernetes.io/enforce=restricted`
and `lab_api annotate namespace logging monitoring sealed-secrets 'argocd.argoproj.io/sync-options=Prune=false,Delete=false'`.
These commands refuse conflicting values. Require `check_protection` to
return true before continuing. If client-side apply tracking was also lost,
restore it from the last reviewed full Namespace document with
`lab_api apply set-last-applied --create-annotation=true -f "$namespace_file"`
where `namespace_file` contains only that one prior Namespace. Expect only
the tracking annotation to change. Never pass a multi-resource file.

After compatibility review and approval run the enforcement phase.

```sh
check_protection && psa_phase enforce none && check_protection
make pod-security
```

Expect true on both sides of three names, the table's labels, unchanged Pod
identities from the label update and only the documented agent warnings.
Existing Pods are not evicted. The next Pod admission is what matters.
Repeat the previews before changing the K3s minor and review all pins.

### Investigate failures

```sh
lab_api get events -A --field-selector type=Warning \
  -o custom-columns='NS:.metadata.namespace,OBJECT:.involvedObject.name,REASON:.reason'
lab_api get --raw /metrics | grep '^pod_security_'
make status monitoring-targets logging-status tracing-status credentials-status
```

Look for FailedCreate on ReplicaSets and DaemonSets before expecting Pod
logs. Inspect the named event locally for the rejected field and compare
the effective Pod and container settings. A Pod admitted but stuck in
CreateContainerConfigError may have an incompatible image UID. For
CrashLoopBackOff check the container's mounts and effective IDs. Review
[incident response](monitoring.md#incident-response) for sync failures,
target loss and recovery. Expect Ready nodes, Synced and Healthy apps,
working ingestion and reconciled credentials. Admission counters were
visible at the API. The lab's Prometheus filter does not retain these
series. Audit delivery has not been verified.

Check Prometheus for new restarts with
`sum by(namespace) (increase(kube_pod_container_status_restarts_total[1h]))`.
Search Loki without printing raw log lines.

```logql
sum by (namespace) (count_over_time({namespace=~".+"} |~ "(?i)permission denied|read-only file system|violates PodSecurity|runAsNonRoot|createcontainerconfigerror|failedcreate" [1h]))
```

Investigate increases by workload. Empty results can mean missing data.
A rejected Pod cannot emit application logs. Verify the telemetry pipeline
and look at API responses and events first.

For proxy failures revert the values change through a reviewed PR, update
its validation expectation together if needed and repeat rollout and
scrape checks. Prefer a narrowly scoped writable mount for a proven write
path. Never grant root as a workaround. For admission failures fix the
template first. If emergency restoration is authorised, revert the Git
policy and restore only the labels changed by this rollout. For example,
if platform-lab previously had no enforcement labels, preview with
`lab_api label namespace platform-lab pod-security.kubernetes.io/enforce- pod-security.kubernetes.io/enforce-version- --dry-run=server`
then repeat without the dry-run flag only after approval. Keep warnings
during recovery. Never remove the pre-existing Restricted level on
sealed-secrets. Recheck policy and application health. Git alone cannot
restore manually managed labels. No namespace or volume deletion is needed.

## Validate without deploying

```sh
make validate
lab_api create --dry-run=client --validate=strict -f "$security" -o name
lab_api create --dry-run=server --validate=strict -f "$security/namespace.yaml"
```

Expect passing repository checks and seven objects including one Namespace.
The last command tests creation of a fresh namespace without saving it.
If `security-lab` exists, stop. Never adopt or relabel an existing namespace.

On 29 December 2026 neither lab namespace, quota nor LimitRange existed.
Dry-running a Namespace cannot make it available to another request.
For absent targets only, repeat this **dry-run-only** fallback. The stream
also rewrites the RoleBinding subject. Never persist the substitutions.

```sh
for file in reader deny-ingress allow-ingress client-egress; do
  sed -e 's/namespace: platform-lab$/namespace: default/' \
      -e 's/namespace: security-lab$/namespace: default/' "$security/$file.yaml" |
    lab_api -n default create --dry-run=server --validate=strict -f - || break
done
```

All six namespaced objects and the three secure Pod examples below passed
strict server dry runs in `default`. The original RBAC rules and subject
were checked separately. This verifies API acceptance under that namespace's
defaults. Target admission, effective grants, isolation, runtime and cleanup
remain manual checks. Never remove the dry-run flag from a negative test.

## Grant only Pod reads

A [Role](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
defines namespaced permissions. A ClusterRole can describe reusable
namespaced rules and cluster-scoped access. A RoleBinding grants a Role
or the namespaced permissions of a ClusterRole in the binding's namespace.
A ClusterRoleBinding grants a ClusterRole across the cluster. Grants add
up. A narrow binding cannot cancel rights from another binding.

[reader.yaml](../../tests/kubernetes/security-basics/reader.yaml) creates
an identity with automatic token mounting disabled. Its only rule targets
core API `pods`. `get` reads one object, `list` returns a collection and
`watch` streams changes. Pod specs can expose literal environment values.
Logs, exec and Secret objects are separate resources or subresources.
No application uses this account.

Before granting access, check the exact rule and subject with a client
dry run. The client parses manifests without saving them.
Expect `true`. Stop on a changed verb, resource, binding or identity.

```sh
workload create --dry-run=client --validate=strict -f "$security/reader.yaml" -o json |
  jq -se 'length==3 and all(.[]; .metadata.namespace=="platform-lab") and
    .[0].kind=="ServiceAccount" and .[0].metadata.name=="platform-reader" and
    .[0].automountServiceAccountToken==false and
    .[1].kind=="Role" and .[1].metadata.name=="pod-reader" and
    .[1].rules==[{apiGroups:[""],resources:["pods"],verbs:["get","list","watch"]}] and
    .[2].kind=="RoleBinding" and .[2].metadata.name=="platform-reader-binding" and
    .[2].roleRef=={apiGroup:"rbac.authorization.k8s.io",kind:"Role",name:"pod-reader"} and
    .[2].subjects==[{kind:"ServiceAccount",name:"platform-reader",namespace:"platform-lab"}]'
```

If `platform-lab` is absent, manually create only its existing Namespace
definition. Skip creation for your own verified lab. No Pod quota is used.

```sh
lab_api create --save-config -f "$governance/namespace.yaml"
```

```sh
workload get serviceaccount/platform-reader role/pod-reader rolebinding/platform-reader-binding --ignore-not-found -o name
workload get rolebindings -o json |
  jq -r '.items[] | select(.roleRef.kind=="Role" and .roleRef.name=="pod-reader") | .metadata.name'
workload create --dry-run=server --validate=strict -f "$security/reader.yaml"
reader() {
  lab_api --as=system:serviceaccount:platform-lab:platform-reader \
    --as-group=system:authenticated --as-group=system:serviceaccounts \
    --as-group=system:serviceaccounts:platform-lab auth can-i "$@"
}
reader_checks() {
  for verb in get list watch create update patch delete; do
    echo "$verb pods"
    reader "$verb" pods -n platform-lab
  done
  for verb in get list watch; do
    echo "$verb secrets"
    reader "$verb" secrets -n platform-lab
  done
  echo 'logs, exec, then Pod access in default'
  reader get pods --subresource=log -n platform-lab
  reader create pods --subresource=exec -n platform-lab
  reader get pods -n default
}
reader_checks
```

Require no collisions or dangling bindings to `pod-reader`, three dry-run
successes and 13 `no` answers before creation. Creating a missing Role
could activate an old binding. All reviews returned `no` at discovery.
`auth can-i` asks for an authorization review, even for an identity
that does not exist yet.
It neither performs the tested action nor issues a token. Include normal
ServiceAccount groups to detect inherited permissions. Expected denials
return status 1, so run interactively without `errexit`. A `Forbidden` error
about impersonation means the operator lacks rights. Stop, do not grant
yourself extra privileges.

```sh
workload create -f "$security/reader.yaml"
workload describe role pod-reader
workload describe rolebinding platform-reader-binding
reader_checks
```

Verify the sole subject, role reference and rule. Expect only the first
three answers to become `yes`. If propagation takes a moment, repeat the
reviews. For extra grants, inspect the earlier binding inventory, including
groups, and revoke this exercise's binding. Avoid displaying actual Pods.

### Disposable Secret

A Secret stores namespaced bytes. Base64 in `data` is reversible transport
encoding. TLS protects transit. Encryption at rest protects stored data
with separately protected keys. Neither prevents authorized API reads.
Here K3s reported encryption **disabled**. Follow
[Secret handling guidance](https://kubernetes.io/docs/concepts/security/secrets-good-practices/).
Limit get, list and watch. A principal able to create Pods might also mount
Secrets indirectly. Keep real values out of arguments, Git, logs and demos.

```sh
workload create secret generic reader-dummy --from-literal=sample=disposable -o name
reader get secret/reader-dummy -n platform-lab
```

Expect only the new object's name and `no`. The literal is public test
text. Never substitute a credential. On `AlreadyExists` stop and leave
that object untouched. Only after successful creation, remove your dummy.

```sh
workload delete secret/reader-dummy
```

### Revoke the reader

Remove only objects created above, starting with the grant. On partial
creation, omit any object you did not create.

```sh
workload delete rolebinding/platform-reader-binding
reader_checks
workload delete role/pod-reader serviceaccount/platform-reader
workload get -f "$security/reader.yaml" --ignore-not-found -o name
```

Expect all answers back to `no` and no names. Leave `platform-lab` intact.
If you created it solely for this exercise use the
[full reset inventory](workload-basics.md#clean-up-safely) before considering
removal. Namespace deletion can destroy retained storage.

## Prepare a fresh sandbox

Create [the isolated namespace](../../tests/kubernetes/security-basics/namespace.yaml)
only after the absence check above. Keep this terminal open. The recorded
UID helps prevent changes to a different namespace after a recreation.

```sh
scratch_uid=$(lab_api create -f "$security/namespace.yaml" -o jsonpath='{.metadata.uid}')
own_scratch() {
  [[ -n "$scratch_uid" ]] &&
    [[ "$(lab_api get ns security-lab -o jsonpath='{.metadata.uid}')" == "$scratch_uid" ]]
}
own_scratch && lab_api get namespace security-lab --show-labels
scratch get sa default
scratch get pod,networkpolicy,resourcequota,limitrange
```

Require a successful identity check, three Restricted labels pinned to the
server minor v1.37, the default account (retry while initializing) and no
other listed objects. Stop on any collision. Reuse the existing budget
definitions in this namespace only. The source files explicitly target
`platform-lab`, so change the namespace only in the streamed copies and
drop inherited Nginx labels. The explicit scratch namespace and `create`
guard against applying these over the live policies.

```sh
scratch_budget() {
  lab_api create --dry-run=client -f "$governance/limitrange.yaml" -f "$governance/resourcequota.yaml" -o json |
    jq -s '{apiVersion:"v1",kind:"List",items:map(.metadata.namespace="security-lab" | del(.metadata.labels))}'
}
own_scratch && scratch_budget | scratch create --dry-run=server --validate=strict -f -
own_scratch && scratch_budget | scratch create -f -
scratch describe resourcequota lab-budget
scratch describe limitrange container-defaults
```

Wait for populated usage. Require space for three Pods, requests of
70m CPU and 48Mi memory, limits of 300m and 128Mi. This fits the six-Pod
budget of 500m/512Mi requests and 2 CPU/1Gi limits. Defaults only fill
omitted values. An absent quota on a fresh cluster provides no capacity
guarantee. Check `lab_api top nodes` for VM pressure as well.

### Reuse hardened Pod specs

```sh
policy_server() {
  lab_api create --dry-run=client -k "$lesson" -o json |
    jq 'select(.kind=="Deployment" and .metadata.name=="nginx") |
      {apiVersion:"v1",kind:"Pod",metadata:{name:"policy-server",
       labels:{exercise:"policy-server"}},spec:.spec.template.spec}'
}
policy_client() {
  lab_api create --dry-run=client -f "$client" -o json |
    jq --arg name "$1" '.metadata={name:$name,labels:{exercise:"policy-client"}} |
      del(.spec.affinity) |
      if $name=="policy-allowed" then .metadata.labels.access="http" else . end'
}
policy_server | scratch create --dry-run=server --validate=strict -f -
for name in policy-allowed policy-control; do
  policy_client "$name" | scratch create --dry-run=server --validate=strict -f -
done
```

Each stream has fresh metadata and takes its namespace from `scratch`.
The server copies one rendered [Nginx template](workload-basics.md#what-the-manifests-teach)
without its original labels. The two [BusyBox clients](../../tests/kubernetes/network-client.yaml)
omit Nginx placement rules. Only one gets `access=http`. Expect three
accepted Pod dry runs. Reuse of the pinned Nginx 1.30.9 Alpine and BusyBox
1.37.0 glibc indexes keeps Linux ARM64 and AMD64 support, rechecked
against Docker Hub on 29 December 2026.

| Setting | What to verify |
| --- | --- |
| `runAsNonRoot` and numeric UID/GID | The kubelet refuses root. Nginx uses 101, both BusyBox labs use 65534. |
| `allowPrivilegeEscalation: false` and drop `ALL` | Prevent privilege gain through exec and drop Linux capabilities. Nginx uses the permitted pod-local low-port sysctl to bind TCP 80. |
| `seccompProfile.type: RuntimeDefault` | The runtime filters system calls. Investigate denied calls before considering exceptions. |
| `readOnlyRootFilesystem: true` | Block image filesystem writes. Nginx gets writable scratch mounts and group 101. Clients need no writes. The [storage Pod](storage-basics.md#validate-without-provisioning) writes only to its separate data mount and probes writability. |
| `automountServiceAccountToken: false` | These containers need no Kubernetes credentials. Disabling automatic injection reduces exposure. It does not revoke permissions or prevent explicit token projections. |

## Compare Pod Security Standards

[Privileged](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
places no Pod Security restrictions. Baseline blocks common escalation
paths including `NET_ADMIN`. Restricted further requires non-root execution,
capability drops, seccomp and no privilege escalation. Read-only roots and
token opt-out are extra safeguards. In [Pod Security Admission](https://kubernetes.io/docs/concepts/security/pod-security-admission/),
`enforce` rejects violating Pods, `warn` alerts the caller and `audit` adds
an annotation to an audit event if recorded. Do not assume audit logging
is enabled. Submit Pods directly because controllers can be admitted before
their Pods are rejected.

**Optional, manual, empty private sandbox only.** Skip this comparison on a
shared cluster. It temporarily lowers enforcement for *any* Pod creator in
`security-lab`. Keep warn and audit Restricted. Never run this against
`platform-lab` or system namespaces. The subshell restores enforcement on
exit. Both unsafe variants exist only in a server dry run.

```sh
set_level() {
  own_scratch && lab_api label namespace security-lab --overwrite \
    "pod-security.kubernetes.io/enforce=$1"
}
(
  own_scratch || exit 1
  existing=$(scratch get pods -o name) && [[ -z "$existing" ]] || exit 1
  trap 'set_level restricted' EXIT
  for level in privileged baseline restricted; do
    set_level "$level" || exit 1
    echo "$level"
    policy_client psa-trial |
      jq '.spec.containers[0].securityContext.capabilities.add=["NET_ADMIN"]' |
      scratch create --dry-run=server --validate=strict -f -
    policy_client psa-trial |
      jq '.spec.containers[0].securityContext.allowPrivilegeEscalation=true' |
      scratch create --dry-run=server --validate=strict -f -
  done
)
```

| Enforce | Add NET_ADMIN | Allow privilege escalation |
| --- | --- | --- |
| Privileged | Accepted with warning | Accepted with warning |
| Baseline | Forbidden | Accepted with warning |
| Restricted | Forbidden | Forbidden |

Allow a moment for namespace label propagation. A rejection must cite Pod
Security. A quota, schema or RBAC error proves something else. Unexpected
acceptance can indicate exemptions. Stop and inspect labels. After an
interruption restore Restricted immediately and verify before proceeding.

```sh
set_level restricted
lab_api get namespace security-lab --show-labels
scratch get pods
```

Expect all three modes Restricted and no Pods. If the terminal was lost,
verify ownership independently before restoring with
`lab_api label namespace security-lab pod-security.kubernetes.io/enforce=restricted --overwrite`.
Never relabel an unfamiliar namespace.

## Platform network isolation

Use the [dedicated lab helpers](workload-basics.md#select-the-target)
from the root in zsh. No scratch namespace is required. The
[communication matrix](../architecture/kubernetes-cluster.md#network-isolation-and-required-flows)
explains ownership and exceptions. For an isolated label experiment
see [the manual lab](#observe-network-isolation).

### Inspect both ends

```sh
make status
lab_api get ns --show-labels
lab_api get networkpolicy -A
lab_api get deploy,sts,ds,job,cronjob,pods -A -o wide --show-labels
lab_api get svc,ingress,ingressroutetcp -A
lab_api get endpointslices -A -o json | jq -r '.items[] |
  [.metadata.namespace,.metadata.labels["kubernetes.io/service-name"],
   ([.ports[]?.port]|join(",")),([.endpoints[]?|select(.conditions.ready)|.addresses[]]|join(","))]|@tsv'
lab_api -n monitoring describe networkpolicy
lab_api -n argocd describe networkpolicy
```

Require the dedicated API, three Ready nodes and expected names. Match
each policy target against Pod labels. Follow Service selectors to ready
addresses and backend ports. The idle ApplicationSet has no ready address.
For Flannel, forwarding rules and DNS see [network checks](k3d.md#trace-the-network-layers)
and [controller evidence](#inspect-the-security-boundary).

Within [a peer](https://kubernetes.io/docs/concepts/services-networking/network-policies/),
namespace and Pod selectors are AND. Separate peers are OR. A Pod selector
alone uses the policy's namespace. An empty target selects all Pods there.
An empty rule grants every path in that direction. A policy with an empty
rule **list** grants none. Matching allowances add together, independent
of policy order. Source egress and destination ingress must both allow a
new connection. Replies are implicit. A second deny cannot cancel a grant.

### Stage and verify ingress

```sh
make validate
lab_api apply --dry-run=server --validate=strict -f observability/prometheus/resources/network.yaml -o name
lab_api -n argocd get applications -o json |
  jq -r '.items[]|[.metadata.name,.status.sync.status,.status.health.status,
    (.status.sync.revisions[-1]//.status.sync.revision)]|@tsv'
make monitoring-targets
make credentials-status
make logging-status
make tracing-status
```

Require clean [policy checks](../../scripts/network-policy.rb), six
admission previews, all Applications Synced and Healthy at their reviewed
revision, working credentials, all scrape targets up (27 at assessment),
Alertmanager discovery, three working Grafana data sources and recent log
and trace data. CI uses the existing chart and manifest targets. The
policy check compares each allowed peer, protocol and port, pins the sole
server /32 exception and checks rendered backend labels and ports. CI
and dry-runs cannot demonstrate packet delivery.

1. Compare the baseline with the fresh connections below. Preserve
   kubeconfig access independent of the dashboard. Stop on pre-existing
   failures. Review changes and require green PR checks.
2. On protected main the monitoring Application installs workload
   allowances at wave -2 before changing monitoring-ingress at -1 to
   default-deny. Fresh installs use the same waves before workload rollout.
   Waves order API writes. Allow time for node convergence. Keep pruning
   disabled. Never apply the GitOps file manually.
3. Repeat the checks above. Confirm six policies in monitoring, the new
   Git revision and no target loss. Only then use the [Argo CD upgrade](argocd.md#upgrade-and-troubleshoot)
   for a reviewed bootstrap values change. No upgrade is needed on a
   fresh install. Verify TLS, credentials, controller sync and all three
   Argo metrics targets again.

### Fresh connection checks

```sh
nginx_http() {
  lab_api -n platform-lab exec deploy/nginx -- curl -sS --noproxy '*' \
    --connect-timeout 3 --max-time 5 -o /dev/null -w '%{http_code}\n' "$1"
}
lab_api -n platform-lab exec deploy/nginx -- nslookup lab-prometheus.monitoring.svc.cluster.local.
nginx_http http://nginx.platform-lab.svc/
nginx_http http://monitoring-grafana.monitoring.svc/api/health || echo 'Check expected monitoring denial'
nginx_http http://argocd-server.argocd.svc/ || echo 'Check expected server denial'
for pair in server:8083 application-controller:8082 repo-server:8084; do
  ip=$(lab_api -n argocd get pods -l "app.kubernetes.io/name=argocd-${pair%:*}" \
    -o jsonpath='{.items[0].status.podIP}') || break
  test -n "$ip" || break
  nginx_http "http://$ip:${pair#*:}/metrics" || echo 'Check expected metrics denial'
done
curl -fsS --noproxy '*' --resolve nginx.lab.test:8080:127.0.0.1 \
  -o /dev/null -w '%{http_code}\n' http://nginx.lab.test:8080/
```

Run each command independently in an interactive shell. Expected denials
return a nonzero status. DNS must return the current Prometheus ClusterIP.
The internal Nginx control and loopback route must each return 200. Direct
Grafana must fail. Before the Helm change the Argo server redirected
(307) and all three metrics calls returned 200. Afterward require a
connection failure (000 with refusal or timeout) on those four calls.
Any HTTP response, including 401 or 403, means the port was reachable.
Rule out a bad name, empty EndpointSlice, TLS failure or stopped listener
using the successful Traefik and Prometheus controls. A stale keepalive
or a port-forward cannot prove isolation.

### Verify Grafana egress

Run the [ingress checks](#stage-and-verify-ingress) first. The second
change adds egress to the existing grafana policy. On fresh installs the
final policy arrives before the Deployment. Never remove enforcement to
create a baseline. Check actual Grafana access with `make monitoring-targets`.

**Optional, explicit approval required.** Grafana lacks a shell. The
following zsh check reuses the pinned [network client](../../tests/kubernetes/network-client.yaml).
The Pod gets Grafana's network permissions through the name label. It has
no instance label, service account token, credentials or mounted data.
Use it only for readiness and DNS tests. Stop if quotas are tight, any
selector could adopt it or any admission mutation adds access. Remove
it immediately after testing. Its 15-minute deadline stops execution,
but the Pod object still needs cleanup.

```sh
set -o pipefail
probe_spec() {
  ruby -ryaml -rjson -e '
    o=YAML.safe_load(File.read("tests/kubernetes/network-client.yaml"))
    o["metadata"]={"generateName"=>"policy-check-", "namespace"=>"monitoring",
      "labels"=>{"app.kubernetes.io/name"=>"grafana","exercise"=>"policy-check"}}
    o["spec"].delete("affinity")
    o["spec"]["activeDeadlineSeconds"]=900
    puts JSON.generate(o)'
}
probe_labels=$(probe_spec | jq '.metadata.labels')
lab_api -n monitoring get svc,rs,sts,ds -o json | jq -e --argjson labels "$probe_labels" '
  [.items[] | (.spec.selector.matchLabels // .spec.selector) as $s |
   select($s!=null and ($s|length)>0 and ($labels|contains($s)))] | length==0'
lab_api -n monitoring get quota,limitrange
probe_spec | lab_api -n monitoring create --dry-run=server -f - -o json |
  jq '[.metadata.labels,.spec.automountServiceAccountToken,.spec.volumes,.spec.activeDeadlineSeconds]'
```

Require true for the selector check, capacity for one 10m/8Mi request
and 50m/32Mi limit, only the two expected labels, token mounting false,
no volumes and a 900-second deadline. Check for expression selectors
manually if controllers change. Use the generated name and UID for this
session only.

```sh
created=$(probe_spec | lab_api -n monitoring create -f - -o json)
probe=$(jq -er '.metadata.name' <<<"$created")
probe_uid=$(jq -er '.metadata.uid' <<<"$created")
lab_api -n monitoring wait --for=condition=Ready "pod/$probe" --timeout=70s
lab_api -n monitoring get endpointslice -o json |
  jq -e --arg uid "$probe_uid" 'all(.items[].endpoints[]?;.targetRef.uid!=$uid)'
```

Require Ready and true. Use fresh processes for each test. On first
adoption compare before and after the reviewed PR reaches main and the
monitoring Application syncs. The same client must still be running.

```sh
dns_ip=$(lab_api -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
lab_api -n monitoring exec "$probe" -- nc -vz -w 3 "$dns_ip" 53
probe_test() {
  lab_api -n monitoring exec "$probe" -- sh -ec '
    nslookup lab-prometheus.monitoring.svc.cluster.local.
    for target in lab-prometheus.monitoring.svc:9090/-/ready loki.logging.svc:3100/ready tempo.monitoring.svc:3200/ready; do
      echo "$target"
      wget -T 4 -qO - "http://$target"
    done
    wget -T 4 -O /dev/null http://nginx.platform-lab.svc:80/
  '
}
probe_test
```

Expect a TCP connection to CoreDNS, a successful DNS lookup and three
ready responses. Nginx has no ingress isolation. The last request must
fail at connect time after enforcement, even while
`nginx_http http://nginx.platform-lab.svc/` returns 200. An expired Pod,
DNS error, missing executable or HTTP error is inconclusive. Confirm the
policy includes Egress with `lab_api -n monitoring describe networkpolicy grafana`.
The client proves selector behaviour. Separately verify real dashboard
and data source traffic after sync.

```sh
if [[ "$probe" == policy-check-* && -n "$probe_uid" ]] &&
  [[ $(lab_api -n monitoring get pod "$probe" -o jsonpath='{.metadata.uid}') == "$probe_uid" ]]; then
  lab_api -n monitoring delete pod "$probe" --wait --timeout=60s
  lab_api -n monitoring get pod "$probe" --ignore-not-found -o name
fi
```

Expect only the generated Pod deleted and no final name. On an identity
mismatch stop and investigate. Never delete by the Grafana label.
To roll back this stage restore the previously reviewed ingress-only
grafana spec and matching CI expectation through a reviewed PR. This
reopens outbound traffic and needs explicit approval. Prefer correcting
a specific missing peer. Verify the three data sources and ingress first.

### Diagnose and recover networking

| Symptom | Investigation and action |
| --- | --- |
| Unknown host | Compare the nslookup answer with kube-dns, Pod resolver, DNS namespace and both 53 protocols. Test the current IP separately. |
| Empty slice or 503 | Compare the Service selector, Pod readiness and named targetPort. Fix the producing template. Policy changes cannot create endpoints. |
| Service fails while ready Pod IP succeeds | Recheck translated ports, node placement and kube-proxy. Host or node traffic can take a different path. Check the observed peer after translation. |
| Both fail or an unexpected source succeeds | Describe all policies in both namespaces. Check AND versus OR, missing namespace selectors, protocol defaults, additional grants and controller hooks. Compare fresh connections from trusted and unrelated sources. |
| Traefik 504 or GitOps comparison failure | Check route, upstream port and Traefik labels. Inspect Application condition types and compared revision with `make argocd-status`. Check controller → repo server 8081, Redis 6379, DNS and outbound HTTPS including redirects. |
| Missing scrape, logs or traces | Use [collection troubleshooting](monitoring.md#troubleshoot-collection), `make monitoring-targets logging-status tracing-status` and `make monitoring-diagnose`. Compare actual endpoints with the matrix, especially Alloy → Loki 3100 and Alloy → Tempo 4317. Check `up == 0`, Loki errors and recent ingress spans. |

Run `lab_api get events -A --field-selector type=Warning` locally and
redact sensitive details. A dropped packet need not generate an event.
No per-flow or per-policy drop telemetry is assumed.

Recover one boundary at a time. Use the independent API client and
[Helm rollback](argocd.md#ownership-and-recovery) for a bootstrap regression.
For monitoring restore the missing exact permission in a reviewed PR.
Keep the default deny. If a migration needs reversal, reinstate the
previous reviewed policy contents before retiring any obsolete grants.
With pruning disabled a removed file leaves live rules. Inspect tracking
IDs and all additive permissions, require separate approval for removal
and verify the inventory afterward. Do not delete namespaces or PVCs.
Repeat all positive and negative checks and compare application revisions.

## Observe network isolation

[NetworkPolicies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
select Pods and directions. Allowed connections are the union of applicable
rules per direction. Both source egress and destination ingress must permit
the flow. Replies are implicit. Labels are selectable metadata, so anyone
able to create or relabel Pods may imitate a client. This lab demonstrates
IP and port filtering, without application authentication or encryption.

### Establish a control

```sh
scratch get pods,networkpolicies
scratch describe resourcequota lab-budget
lab_api get namespace kube-system --show-labels
lab_api -n kube-system get service kube-dns -o json | jq '.spec.selector,.spec.ports'
for file in deny-ingress allow-ingress client-egress; do
  scratch create --dry-run=server --validate=strict -f "$security/$file.yaml" || break
done
```

Require an empty sandbox, the headroom above, `kubernetes.io/metadata.name=kube-system`,
`k8s-app=kube-dns` and both UDP and TCP 53. Expect three dry-run successes.
After approval, start only the three temporary Pods. No Service publishes
them. Before isolation other Pods may also reach the test server.

```sh
own_scratch && policy_server | scratch create -f -
for name in policy-allowed policy-control; do
  own_scratch && policy_client "$name" | scratch create -f - || break
done
scratch wait --for=condition=Ready pod/policy-server pod/policy-allowed pod/policy-control --timeout=120s
scratch get pods -o wide --show-labels
scratch describe resourcequota lab-budget
```

Expect three Ready Pods, only `policy-allowed` carrying `access=http` and
the calculated resource totals. Clients sleep for 20 minutes. On timeout
or image pull errors inspect `scratch get events --sort-by=.lastTimestamp`.
If a client completes, clean up and repeat with a fresh namespace.

```sh
compare_http() {
  local ip name
  ip=$(scratch get pod policy-server -o jsonpath='{.status.podIP}') || return 1
  [[ -n "$ip" ]] || return 1
  for name in policy-allowed policy-control; do
    echo "$name"
    scratch exec "$name" -- wget -Y off -T 4 -O - "http://$ip:80/"
  done
}
compare_http
```

Use fresh connections to the current Pod IP so DNS, Services and ingress
cannot explain the result. Both clients should print the Nginx page.
Kubelet probes can still succeed under ingress isolation. They do not
test client access.

### Change one rule at a time

```sh
own_scratch && scratch create -f "$security/deny-ingress.yaml"
compare_http
```

[Empty ingress rules](../../tests/kubernetes/security-basics/deny-ingress.yaml)
isolate only `exercise=policy-server`. Expect both calls to fail after
convergence. A timeout or network rejection is normal. An exec error,
missing binary or HTTP error is inconclusive. Repeat `compare_http` after
a few seconds before interpreting any policy change.

```sh
own_scratch && scratch create -f "$security/allow-ingress.yaml"
compare_http
```

The [allow rule](../../tests/kubernetes/security-basics/allow-ingress.yaml)
adds same-namespace clients matching **both** labels on TCP 80. Expect
the page only from `policy-allowed`. The control's nonzero exit is expected.

```sh
own_scratch && scratch create -f "$security/client-egress.yaml"
scratch exec policy-allowed -- nslookup kubernetes.default.svc.cluster.local.
compare_http
scratch describe networkpolicy
```

The [egress policy](../../tests/kubernetes/security-basics/client-egress.yaml)
selects both clients. It permits server HTTP and DNS, including TCP fallback.
The DNS namespace and Pod selectors share one peer, requiring both. Separate
peers would broaden access. Expect the Kubernetes Service address, then
the same HTTP split. Different DNS forwarding or Service translation can
affect policy matching. Recheck the DNS selectors and
[network path](workload-basics.md#networking-and-ingress) before changing rules.
If both clients pass, inspect destination labels, other additive policies
and controller evidence. If both fail, compare the client labels, port
and server readiness. Never edit system components to make this test pass.

### Roll back the rules

Only remove policies you created. To observe each reversal, repeat
`compare_http` after each deletion while the clients are running.

```sh
own_scratch && scratch delete networkpolicy/client-http-and-dns
own_scratch && scratch delete networkpolicy/allow-client-http
own_scratch && scratch delete networkpolicy/deny-server-ingress
compare_http
```

Expect the same split, then both blocked, then both reachable. Removing
the final ingress policy reopens the Pod to other clients. For immediate
teardown, remove the Pods first instead.

## Remove the scratch lab

Verify the recorded UID and named resources. Only after confirming
ownership, remove these objects. Skip anything you did not create. This
also handles a partially completed policy exercise in your fresh sandbox.

```sh
own_scratch && scratch get pod,networkpolicy,resourcequota,limitrange --show-labels
```

```sh
own_scratch && scratch delete pod policy-allowed policy-control policy-server --ignore-not-found --timeout=90s
own_scratch && scratch delete networkpolicy client-http-and-dns allow-client-http deny-server-ingress --ignore-not-found
own_scratch && scratch delete resourcequota/lab-budget limitrange/container-defaults --ignore-not-found
own_scratch && lab_api api-resources --verbs=list --namespaced -o name |
  while read -r kind; do
    scratch get "$kind" -o name || { echo "Inventory failed for $kind"; break; }
  done
```

Require only namespace defaults and events. Stop if any check failed,
anything else remains or ownership is uncertain. Namespace deletion
destroys everything inside. Only with explicit approval for this empty
disposable namespace, run the final block.

```sh
own_scratch && lab_api delete namespace security-lab --timeout=120s
lab_api get namespace security-lab --ignore-not-found -o name
make status
```

Expect no name and three Ready nodes. If deletion stalls, inspect
`lab_api describe namespace security-lab` and resolve remaining resources
without forcing finalizers. This cleanup leaves the independent reader
unchanged. [Revoke it separately](#revoke-the-reader).

## Sealed Secrets

This section is independent of the disposable labs above. Start at the checkout
root on macOS in a fresh zsh session with the [base tools and cluster](infrastructure-setup.md),
Argo CD and the monitoring namespace. Use the reviewed main revision for bootstrap.

```sh
set -o pipefail
set +x
umask 077
k() { kubectl --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 "$@"; }
ss() { k -n sealed-secrets "$@"; }
mon() { k -n monitoring "$@"; }
argo() { k -n argocd "$@"; }
make status
k config current-context
k get namespace argocd monitoring
make validate-secrets
```

Require the dedicated VM, three Ready nodes, k3d-project2027, both namespaces
Active and successful offline checks. The controller checks monitoring at
startup and skips a missing namespace. Create it through the existing monitoring
bootstrap first. Review [ownership](../decisions/0004-local-gitops.md) and the
[recovery procedure](#recover-sealing-keys) before continuing.

### Bootstrap the controller

The operator installs the cluster-scoped CRD separately. The Application
uses the same version with skipCrds. Do not run a second Helm release.
Inspect existing names and stop on foreign objects or unexpected drift.

```sh
k get crd sealedsecrets.bitnami.com --ignore-not-found
k get ns sealed-secrets --ignore-not-found
argo get appproject,application | grep sealed-secrets
docker --context colima-project2027 exec k3d-project2027-server-0 ip -4 addr show flannel.1
```

Expect no existing names on first install. Confirm the server Flannel IP
matches the single /32 in namespace.yaml. Review and change that rule first
if different. Never allow the entire Pod CIDR.

```sh
make -s sealed-secrets-crd | k apply --server-side --field-manager=project2027-crds -f -
k wait --for=condition=Established crd/sealedsecrets.bitnami.com --timeout=60s
k apply -f environments/local/sealed-secrets/namespace.yaml
k apply -f environments/local/sealed-secrets/access.yaml
argo apply -f environments/local/projects/sealed-secrets.yaml
```

A fresh installation has no matches before apply. Expect the CRD Established,
the restricted namespace, internal ingress policy, identity, scoped grants and
AppProject created. On a rebuild restore keys **here**, before registering
the controller or syncing consumers. For an upgrade review the CRD diff
first, back up keys, apply compatible schema additions before the workload
and keep existing keys and CRDs through rollback.

```sh
k patch --local -f environments/local/applications/sealed-secrets.yaml --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":null}}}' -o yaml | argo create --save-config -f -
argo get application sealed-secrets -o json |
  jq '{sync:.status.sync.status,resources:[.status.resources[]?|[.kind,.name,.requiresPruning]]}'
```

Wait for comparison. Review the diff in Argo CD. Expect one Deployment and
two ClusterIP Services, no deletions and no shared resources. After review,
apply the approved auto-sync and self-healing policy on main. Pruning and
cascading deletion stay disabled. Skip create on existing installations.

```sh
argo apply -f environments/local/applications/sealed-secrets.yaml
ss rollout status deployment/sealed-secrets --timeout=180s
make sealed-secrets-status
```

Wait for creation before checking rollout. Require Synced, Healthy and a ready
replica. An empty encrypted credential inventory is expected before adoption.
If the rollout fails, check pod readiness and warning reasons. Revert the
chart, digest and values together by reviewed PR and resync. Never delete the
namespace, CRD, keys or a consumer Secret to fix sync. Pause dependent changes
during an outage. Existing Secrets can still serve workloads.

### Recover sealing keys

A new cluster creates a different key. Without the original keys, old ciphertext
cannot be recovered from Git. See [encrypted export and restoration](#back-up-and-restore-the-key-registry).
Stop before syncing consumers. Restore a verified
encrypted backup only to the approved replacement cluster. If unavailable,
recover credentials from their independent protected sources and reseal after
approval. Never replace a live key, delete old keys or assume a successful
controller rollout proves disaster recovery.

### Install kubeseal and authenticate the certificate

Use [kubeseal 0.41.2](https://github.com/bitnami/sealed-secrets/releases/tag/v0.41.2)
to match controller 0.41.2 in chart 2.22.0. The pinned multi-platform image
includes linux/arm64. Check for an existing client before installing on M3.
Keep one copy on PATH. The download directory contains only public software.

```sh
type -a kubeseal
```

Only if missing, verify the Darwin ARM64 archive before installing it.
Stop at the first error. Add `$HOME/.local/bin` to your shell PATH once.

```sh
(
  set -e
  test "$(uname -sm)" = "Darwin arm64"
  tools=$(mktemp -d)
  curl -fsSL --retry 3 -o "$tools/cli.tgz" \
    https://github.com/bitnami/sealed-secrets/releases/download/v0.41.2/kubeseal-0.41.2-darwin-arm64.tar.gz
  echo "4f9ce57bb69c419f1a94e88e0d2d5755b395f7926e34d99bf91bc8e084e27ae4  $tools/cli.tgz" | shasum -a 256 -c -
  tar -xzf "$tools/cli.tgz" -C "$tools" kubeseal
  mkdir -p "$HOME/.local/bin"
  test ! -e "$HOME/.local/bin/kubeseal"
  install -m 0755 "$tools/kubeseal" "$HOME/.local/bin/kubeseal"
)
export PATH="$HOME/.local/bin:$PATH"
kubeseal --version
seal() {
  kubeseal --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 \
    --controller-namespace=sealed-secrets --controller-name=sealed-secrets "$@"
}
work=$(mktemp -d)
seal --fetch-cert > "$work/public.pem"
openssl x509 -in "$work/public.pem" -noout -dates -fingerprint -sha256
```

Expect archive OK, matching version and a currently valid certificate.
The authenticated Kubernetes Service proxy is the trust path. Verify the
fingerprint with a trusted operator on change. A substituted public key can
divert credentials. Never disable TLS verification or accept an arbitrary URL.
Refresh before sealing, especially after renewal or rebuilding.

### Scope and safe inputs

Strict binds each encrypted value to namespace **and** name. Namespace-wide
permits renaming inside the same namespace. Cluster-wide permits replay
anywhere the controller has rights. Neither broader mode is permitted here.
Data key names and metadata remain visible. Keep them free of private details.
This check generates disposable randomness only in memory. It creates no API
objects. Never print the pipeline or enable shell tracing.

```sh
openssl rand -hex 32 |
  mon create secret generic scope-check --from-file=probe=/dev/stdin --dry-run=client -o json |
  seal --scope strict --cert "$work/public.pem" > "$work/probe.json"
seal --validate < "$work/probe.json"
jq '.metadata.name="different"' "$work/probe.json" | seal --validate
jq '.metadata.namespace="default"' "$work/probe.json" | seal --validate
```

Require success for the original and decryption rejection for **each** change.
A proxy timeout or 403 proves nothing about scope. Do not apply this probe.
For approved new credentials use a protected input stream or a silent prompt
in a short-lived subshell. In zsh, `read -rs 'value?Credential: '` followed
by the shell builtin `printf %s "$value"` piped directly to the client-side
`--from-file=KEY=/dev/stdin` step keeps input out of history and process
arguments. Reject empty input, keep xtrace off and unset the variable on exit.
Avoid exported variables, literals, debug logs, plaintext temp files, clipboard
history and verbose HTTP tracing. Mounted files need restrictive permissions
and a reload strategy. Environment values can leak to children and crash dumps,
and require replacement Pods to refresh. A subPath mount also misses updates.
Neither transport protects against an authorised reader or compromised process.

### Adopting metrics authentication

Only monitoring/metrics-auth qualifies for in-place migration. Require approval,
a verified sealing-key backup, the matching private monitoring files, a working
TLS login and a Secret with no other owners. Record its UID. Stop on a mismatch.
The monitoring Application owns only the SealedSecret, wave -2 before the
Traefik middleware at -1. Protect both from pruning. The controller can get
and update this one pre-seeded Opaque Secret. This avoids namespace-wide
create permission, which Kubernetes cannot restrict by resource name.
`skipRecreate` disables the plaintext watch. Deletion or out-of-band changes
require manual investigation even if Argo CD reports Synced.

Before merging an adoption, record the Helm revision, ensure the restricted
controller is healthy and validate the candidate. Review the change to
[discovery](../../bootstrap/argocd/values.yaml) and the existing monitoring
writer. Argo CD rolls when its configuration changes. Keep application sync
paused during recovery if permissions or dependencies are missing.

```sh
helm --kubeconfig "$HOME/.kube/project2027.yaml" --kube-context k3d-project2027 -n argocd list
make sealed-secrets-status
make validate-argocd validate-monitoring
make argocd-upgrade
make argocd-status
k apply -f environments/local/sealed-secrets/access.yaml
k apply -f environments/local/monitoring/access.yaml
argo apply -f environments/local/projects/monitoring.yaml
```

Expect all active Argo CD components Ready and existing Applications Healthy.
If an upgrade fails, inspect rollout status. With approval and no consumers
depending on the new discovery rules, use the recorded good revision with
`helm --kubeconfig "$HOME/.kube/project2027.yaml" --kube-context k3d-project2027 -n argocd rollback argocd "$revision" --wait`.
Reapply the corresponding reviewed grants and project, then repeat status.
Never remove discovery for an active consumer. Restore Alloy by reverting
only the reviewed collector change and verify `make logging-status`.

For adoption use the operator's protected file. This comparison reads the
API response in memory and returns only a boolean. Never inspect raw JSON.

```sh
private="$HOME/.config/project2027/monitoring"
file=observability/prometheus/resources/metrics-auth.yaml
mon get secret metrics-auth -o json | jq -e --rawfile users "$private/users" '
  .type=="Opaque" and .data=={users:($users|@base64)} and
  (.metadata.ownerReferences|length)==0 and (.immutable!=true)'
mon get secret metrics-auth -o custom-columns='UID:.metadata.uid,TYPE:.type'
seal --validate < "$file"
mon apply --dry-run=server --validate=strict -f "$file" -o name
```

Expect true, the same UID before and after, a successful validation and
one SealedSecret name. Confirm no foreign labels, annotations or writers.
Only for a reviewed adoption of the original object, opt in just before
the approved merge. Do not use this to take over a foreign Secret.

```sh
mon annotate secret metrics-auth sealedsecrets.bitnami.com/managed=true \
  sealedsecrets.bitnami.com/skip-set-owner-references=true
```

On a rebuild `make monitoring-init` seeds a missing object with these flags.
After merging, wait for the monitoring Application to observe main and check
both asynchronous reconciliation and actual login. Never manually apply the
encrypted object as a second writer.

```sh
mon wait --for=condition=Synced sealedsecret/metrics-auth --timeout=180s
make sealed-secrets-status
mon get secret metrics-auth -o json |
  jq '{uid:.metadata.uid,type,keys:(.data|keys),owners:(.metadata.ownerReferences|length)}'
for host in prometheus alertmanager; do
  curl -q --noproxy '*' --cacert "$HOME/.config/project2027/project2027-ca.crt" -sS -o /dev/null \
    -w '%{http_code}\n' "https://$host.localhost:8443/-/ready"
  curl -q --noproxy '*' --cacert "$HOME/.config/project2027/project2027-ca.crt" --netrc-file "$private/netrc" \
    -fsS -o /dev/null -w '%{http_code}\n' "https://$host.localhost:8443/-/ready"
done
```

Expect current generation Synced, same UID, Opaque, only `users`, zero owners
and 401 then 200 per host. Argo CD protects the encrypted resource against
pruning and deletion. The template omits a controlling owner reference so
garbage collection will not cascade from a deleted SealedSecret. Direct
deletion or namespace loss still removes the usable Secret.

### Reseal or rotate

For a new independent lab use a separate protected fork and matching
Application sources. Generate private inputs with `make monitoring-init`
only on that fresh target, before monitoring is registered. For a rebuild
of this lab restore matching inputs and keys instead. Reuse the checked-in
identity and protections. Change only the encrypted field, never copy live
object annotations into Git.

```sh
file=observability/prometheus/resources/metrics-auth.yaml
private="$HOME/.config/project2027/monitoring"
seal --fetch-cert > "$work/public.pem"
openssl x509 -in "$work/public.pem" -noout -fingerprint -sha256 -dates
```

After checking the certificate, create a candidate from the matching verifier.

```sh
(
  set -e
  mon create secret generic metrics-auth --dry-run=client --from-file=users="$private/users" -o json |
    seal --cert "$work/public.pem" --scope strict --format json |
    ruby -rjson -ryaml -e '
      obj = YAML.safe_load(File.read(ARGV.first))
      obj.fetch("spec")["encryptedData"] = JSON.parse(STDIN.read).fetch("spec").fetch("encryptedData")
      puts obj.to_yaml' "$file" > "$work/candidate.yaml"
  seal --validate < "$work/candidate.yaml"
  mon apply --dry-run=server -f "$work/candidate.yaml" -o name
  cp "$work/candidate.yaml" "$file"
  make validate
)
```

Review the encrypted change via PR. Resealing preserves the login. For an
approved password rotation separately stage a new high-entropy password
in a protected credential store, regenerate the bcrypt file with
`htpasswd -niB -C 10 observer` reading the password on stdin, and update
only the corresponding client entries in the private netrc at cutover.
Retain the previous encrypted revision and matching private files until
login succeeds. A verifier cannot restore a lost password. After compromise
rotate the application credential too, since an old private key can still
decrypt historical Git revisions.

If a new revision fails, pause automatic [monitoring sync](argocd.md#pause-and-resume)
for **monitoring** and review the condition and events without messages. Restore
the last working ciphertext by PR and matching protected client files. Resume
only after reviewing the diff. If the handover was aborted before any encrypted
resource existed, remove only the two opt-in flags after verifying the original
UID and data. Never strip them from an active target.

```sh
mon annotate secret metrics-auth sealedsecrets.bitnami.com/managed- \
  sealedsecrets.bitnami.com/skip-set-owner-references-
```

For a missing target restore the approved original files and use
`make monitoring-init` after checking all its other prerequisites. Confirm
the controller reconciles on a reviewed encrypted revision change. Recheck
status, UID where preserved and both authenticated routes.

### Back up and restore the key registry

The private registry is in the controller namespace. Its public certificate
encrypts inputs. The private RSA keys decrypt the envelope keys. Renewal every
720h adds a new key. Older ciphertext still requires its historical keys.
Back up all active keys after installation, every renewal and before upgrades
or deletion. Keep prior archives, including keys retired from active use.
Never export to a shell variable, Git, a CI artifact or an unencrypted file.

The approved local destination is an AES-256 encrypted macOS disk image in
`~/.config/project2027/backups`. Its passphrase is separate in the login
Keychain under the image filename, account `project2027`. Restrict access
to the recovery operator. An unlocked volume exposes its contents to that
identity. Use only a trusted Mac. Keep an independently approved off-device
encrypted copy and separately escrow its unlock credential before relying
on this for host loss.

Manual export only, after confirming `k`, `ss` and `seal` above. Use a fresh
image with an independently generated high-entropy password through the
macOS secure prompt, never a command argument. Save it in Keychain. Stop
on any failure. Confirm the image reports encrypted and the mount is the
new volume before writing. Never reuse an existing filename.

```sh
umask 077
vault="$HOME/.config/project2027/backups"
mkdir -p "$vault"
chmod 700 "$vault"
image="$vault/sealed-secrets-backup-$(date -u +%Y%m%dT%H%M%SZ).dmg"
mnt=$(mktemp -d)
mnt=$(cd "$mnt" && pwd -P)
hdiutil create -size 32m -fs HFS+ -volname SealingKeys -encryption AES-256 "$image"
chmod 600 "$image"
hdiutil isencrypted "$image"
hdiutil attach -nobrowse -owners on -mountpoint "$mnt" "$image"
mount | grep -F " on $mnt "
```

Run the following once on that encrypted mount. It preserves identity,
type and key labels and strips server bookkeeping. Require nonzero count.
Key values flow only to the encrypted volume. The subshell detaches on exit.

```sh
(
  set -e -o pipefail
  mount | grep -Fq " on $mnt "
  trap 'hdiutil detach "$mnt"' EXIT
  chmod 700 "$mnt"
  test ! -e "$mnt/keys.json"
  ss get secrets -l sealedsecrets.bitnami.com/sealed-secrets-key=active -o json |
    jq -ceS 'select((.items|length)>0 and all(.items[]; .type=="kubernetes.io/tls" and
      .metadata.namespace=="sealed-secrets" and (.data|keys)==["tls.crt","tls.key"])) |
      {apiVersion:"v1",kind:"List",items:[.items[]|{apiVersion:"v1",kind:"Secret",
      type,data,metadata:(.metadata|{name,namespace,labels})}]|sort_by(.metadata.name)}' > "$mnt/keys.json"
  chmod 600 "$mnt/keys.json"
  jq '.items|length' "$mnt/keys.json"
)
```

Reopen read-only. Use the disposable scope challenge from the same certificate
only. The recovery check consumes output privately and prints no payload.
Success proves the current key works offline. Revalidate historical
ciphertexts against a recovered controller before declaring a rebuild usable.

```sh
hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
seal --recovery-unseal --recovery-private-key="$mnt/keys.json" < "$work/probe.json" |
  jq -e '.metadata.name=="scope-check" and (.data.probe|length)>0' >/dev/null
hdiutil detach "$mnt"
```

**Restore only with approval on an empty replacement registry.** Select the
verified archive, check the context again and review names only. Do not use
apply, force or replace. Stop on collisions. If the controller was already
started, preserve its new keys and get approval for a controlled reload.

```sh
k config current-context
ss get secrets -l sealedsecrets.bitnami.com/sealed-secrets-key=active -o name
hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
jq -e '(.items|length)>0 and all(.items[]; .kind=="Secret" and
  .metadata.namespace=="sealed-secrets" and .type=="kubernetes.io/tls" and
  .metadata.labels["sealedsecrets.bitnami.com/sealed-secrets-key"]=="active")' "$mnt/keys.json"
ss create --dry-run=server -f "$mnt/keys.json" -o name
ss create -f "$mnt/keys.json" -o name
hdiutil detach "$mnt"
```

Require true, expected key names only and successful detach. Start the
controller through Argo CD. External key watching is off. If already running,
after approval use `ss rollout restart deployment/sealed-secrets` then
`ss rollout status deployment/sealed-secrets`. Confirm the existing Git file
with `seal --validate < observability/prometheus/resources/metrics-auth.yaml`
before registering monitoring. A different newest public certificate is
possible after renewal. On failure stop, preserve keys and inspect the backup
date and strict identity. Never blindly reissue a login.

### Inventory and diagnose

```sh
k get secrets -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,TYPE:.type,OWNER:.metadata.ownerReferences[0].kind'
make rbac-audit
```

A missing owner reference alone does not establish ownership. Review managers
and consumers. On the complete platform check the [verified access matrix](#workload-identity-audit).
During bootstrap use the [two focused reviews](#verify-decisions-and-investigate-risk)
after the access files are installed. Keep user workloads out of the key namespace.

| Input and keys | Current owner and migration decision |
| --- | --- |
| monitoring/metrics-auth, Opaque, users | Operator seeds the object. Sealed Secrets maintains the Traefik bcrypt verifier. No password or middleware reference change. |
| monitoring/grafana-admin, Opaque, admin-user, admin-password, secret-key | Operator and Grafana existingSecret. Database password changes separately. Preserve encryption key and [recovery procedure](monitoring.md#recover-grafana-access). |
| monitoring/alertmanager-routes-*, Opaque, alertmanager.yaml | Operator stages immutable routing by content hash. No live notification credentials. Preserve rollback and Operator-generated configurations. |
| monitoring/monitoring-tls and node-metrics-tls | Operator rollback pair and active node proxy pair. Retain the pinned node certificate. |
| monitoring/*-managed-tls and argocd/argocd-server-tls | [cert-manager leaves](tls.md), with the original Argo CD operator files retained for recovery. |
| cert-manager/project2027-ca and cert-manager-webhook-ca | Separate lab signer and webhook authority. Only the lab CA belongs in project clients. |
| argocd/argocd-secret, argocd-initial-admin-secret and argocd-redis, Opaque | Argo CD bootstrap and runtime use admin.password, admin.passwordMtime, server.secretkey, initial password and Redis auth respectively. Keep with original owners. No private repository credential was required. |
| Helm release records, K3s node identities, generated configs, registry keys, reader-dummy | Preserve controller or lab ownership. Never import tokens or generated credentials. |

```sh
make sealed-secrets-status
ss top pods
ss get events --field-selector type=Warning -o custom-columns='REASON:.reason,OBJECT:.involvedObject.name'
mon get sealedsecret metrics-auth -o json |
  jq '{generation:.metadata.generation,observed:.status.observedGeneration,conditions:[.status.conditions[]?|{type,status}]}'
make monitoring-targets
make monitoring-alerts
```

Require one ready replica, matching generations, Synced True, no persistent
warnings and one healthy controller scrape. Requests 25m/64Mi and limits
250m/192Mi share the existing VM. Startup checks TCP, liveness checks /healthz
and readiness checks /readyz. NetworkPolicy admits the server route on 8080
and Prometheus on 8081. No Ingress. In Grafana Explore use Prometheus for
`up{job="monitoring/sealed-secrets"}` (1), and
`sum by (reason) (increase(sealed_secrets_controller_unseal_errors_total[15m]))`
(zero or absent in normal operation). A failed Synced gauge for five minutes
fires SealedSecretReconciliationFailed. Absence of a gauge alone proves
nothing. Use Loki `{namespace="sealed-secrets"}` for event markers only.
A quiet controller may produce no new lines. Never log payloads, attach
credentials to trace attributes or print raw events in diagnostics.

| Symptom | Investigation and recovery |
| --- | --- |
| Certificate 502 despite Ready | Verify the server Flannel source, policy, Service and `ss get endpointslices`. Reapply reviewed single-host policy and retry. |
| 403 or no comparison | Check proxy permission, CRD, controller grants, Argo CD discovery and monitoring project. Repair the narrow missing grant. |
| Decryption failure | Validate the encrypted file and verify scope, namespace, key history and certificate. Restore missing keys with approval. |
| Secret differs despite Synced | Inspect local file provenance and ownership. The plaintext watch is disabled. Investigate tampering before reapplying an approved sealed revision. |

### Datastore boundary

[Inspect encryption status](#inspect-the-security-boundary) separately.
The single K3s 1.37.4 server uses SQLite and reported encryption disabled.
Enabling encryption requires separate approval and a maintenance window.
Use the [host recovery set](disaster-recovery.md) for an online SQLite
copy, matching server token, node identities and the Grafana database.
Keep separate encrypted key archives and protect any future datastore
encryption keys before changing encryption state.
Verify restoration first. For this version [K3s documents](https://docs.k3s.io/cli/secrets-encrypt)
`k3s secrets-encrypt enable`, persisting `--secrets-encryption` on the server
and restarting it. Plan how to persist that setting in K3d without losing
node-local data. Check the start stage and matching hashes before
`k3s secrets-encrypt rotate-keys` and wait for enabled, reencrypt_finished
and matching hashes. A server restart interrupts the only API. Never discard
a key or reverse flags against partially rewritten data. On failure preserve
evidence and use the matched [backup set](https://docs.k3s.io/datastore/backup-restore).
No datastore change is part of controller installation.

### Verify operator credentials

From the checkout root run `make credentials-status` after the [monitoring
setup](monitoring.md#first-installation), a restore or an approved rotation.
This read-only check uses the dedicated lab, [kubeseal](#install-kubeseal-and-authenticate-the-certificate)
and operator files on this Mac. Use the deployed Git revision. The controller
validates the checked-out ciphertext without exposing the verifier.
The existing `make sealed-secrets-status` remains useful during bootstrap,
before the monitoring Application is registered.

- Require a current Synced condition for metrics-auth, matching bcrypt file,
  managed and non-cascading annotations and no controlling owner. Check both
  Prometheus and Alertmanager for HTTP 401 then 200.
- Require matching Grafana bootstrap credentials and encryption key, a
  consistent private netrc and a live administrator identity. [Grafana's
  encryption key](https://grafana.com/docs/grafana/latest/setup-grafana/configure-grafana/#secret_key)
  protects stored settings. Moving the bootstrap password to Git would leave
  SQLite unchanged because [Grafana initializes the login once](https://grafana.com/docs/grafana/latest/setup-grafana/configure-grafana/#admin_password).
  A second writer would compete with [recovery](monitoring.md#recover-grafana-access).
- Expect two matching operator monitoring pairs and four managed leaves.
  Check the [CA and HTTPS gates](tls.md#diagnosis) separately. Check all node-exporter HTTPS targets. An
  expired certificate, wrong endpoint or missing file requires investigation,
  never an insecure bypass. Restore matching pairs or schedule renewal with
  client trust changes. Keep [Argo CD TLS](argocd.md#renew-the-certificate)
  available before GitOps starts on a replacement cluster.
- Expect the anonymous Argo CD API request to return 401. A bootstrap Secret
  warning concerns its presence only. Verify the replacement login in a fresh
  browser session before any approved cleanup. Follow [sign-in](argocd.md#sign-in).
  Keep signing keys, Redis authentication and admin state with Argo CD.

### Protect the operator files

Store these files separately from the sealing-key archive. This backup covers
operator inputs for monitoring and Argo CD TLS. It excludes the Grafana database,
Argo CD admin login, kubeconfig, signing keys and application volumes.
Use the [registry backup procedure](#back-up-and-restore-the-key-registry)
for sealing keys. Both images require separate unlock credentials. Save each in
Keychain under its image filename and escrow separately before relying on it
for Mac loss. Keep independent encrypted copies on approved offline storage.

On a trusted Mac, use a fresh zsh terminal. Run `make credentials-status`
first. After any credential or certificate change, create a new image using a
new random password through the macOS prompt. Never overwrite an old backup.
Stop if `hdiutil isencrypted` does not report YES.

```sh
umask 077
set +x
base="$HOME/.config/project2027"
mkdir -p "$base/backups"
chmod 700 "$base/backups"
files=(monitoring/{monitoring.crt,monitoring.key,node.crt,node.key,grafana,secret-key,users,metrics,netrc}
       argocd/{argocd.localhost.crt,argocd.localhost.key})
image="$base/backups/operator-inputs-$(date -u +%Y%m%dT%H%M%SZ).dmg"
mnt=$(mktemp -d)
mnt=$(cd "$mnt" && pwd -P)
hdiutil create -size 32m -fs HFS+ -volname OperatorInputs -encryption AES-256 "$image"
chmod 600 "$image"
hdiutil isencrypted "$image"
```

Mount privately, copy only the allowlist, detach, then verify every file
against a fresh read-only mount. Require both detach operations and all
eleven comparisons to succeed. Stop on failure and preserve the last good
archive. If interrupted, check `mount` and detach any remaining mount.

```sh
(
  set -e -o pipefail
  hdiutil attach -nobrowse -owners on -mountpoint "$mnt" "$image"
  trap 'hdiutil detach "$mnt"' EXIT
  mount | grep -Fq " on $mnt "
  chmod 700 "$mnt"
  mkdir -m 700 "$mnt/monitoring" "$mnt/argocd"
  for f in "${files[@]}"; do
    test -f "$base/$f" && test ! -L "$base/$f" || exit 1
    install -m 600 "$base/$f" "$mnt/$f"
  done
  hdiutil detach "$mnt"
  hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
  for f in "${files[@]}"; do cmp -s "$base/$f" "$mnt/$f"; done
  echo "Verified ${#files[@]} files"
)
```

For recovery on a clean Mac only, define `base`, `mnt` and `files` as above.
Set `image` to the verified existing image path. Restore before the [Argo CD
certificate step](argocd.md#set-up-tls-once) and monitoring initialization.
The following refuses existing directories. On partial failure preserve
the recovered files and investigate before resuming.

```sh
(
  set -e
  hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
  trap 'hdiutil detach "$mnt"' EXIT
  mkdir -p -m 700 "$base"
  test ! -L "$base"
  for dir in monitoring argocd; do
    test ! -e "$base/$dir" && test ! -L "$base/$dir" || exit 1
  done
  mkdir -m 700 "$base/monitoring" "$base/argocd"
  for f in "${files[@]}"; do
    test -f "$mnt/$f" && test ! -L "$mnt/$f" || exit 1
    install -m 600 "$mnt/$f" "$base/$f"
    cmp -s "$base/$f" "$mnt/$f"
  done
)
```

Re-establish local certificate trust only after verifying the recovered
certificates. Recheck `make credentials-status` after full bootstrap. Archive
comparison tests file recovery. A replacement-cluster drill is separate.

## Vulnerability management

Run from the checkout root in macOS zsh with `set -o pipefail` after
[tool setup](infrastructure-setup.md#1-install-tools-and-clone). Scanning
needs outbound HTTPS and no running lab. See the
[decision](../decisions/0005-vulnerability-scanning.md).

```sh
make install-trivy
.local/trivy --version
.local/trivy image --help | grep -E 'platform|image-src|image-config-scanners|db-repository'
make validate-security
jq '.version,.database,.blocked' .local/security.json
```

Expect 0.77.0, remote image, platform, DB and config-secret options,
passing policy tests and manifest validation, severity totals, and an empty
blocked list on the initial baseline. Use `make validate` for the full suite.
The installer is idempotent and needs no sudo or PATH changes. It verifies
the archive before extraction, then the executable before use, on Darwin
ARM64 and the Linux x86-64 runner. The CLI runs locally in standalone mode.
It analyses OS package metadata and supported application dependencies
against a local DB, scans image layers and image config for credentials,
and evaluates configuration with the release's embedded checks.

### Trust and update procedure

The [March incident](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)
affected CLI 0.69.4, Docker Hub 0.69.5/6 and retagged scanner and setup
actions. Review the [investigation](https://github.com/aquasecurity/trivy/discussions/10462)
and [advisories](https://github.com/aquasecurity/trivy/security/advisories)
before changing pins. [0.77.0](https://github.com/aquasecurity/trivy/releases/tag/v0.77.0)
was the current stable release reviewed on 2027-01-02. It also postdates
the Helm archive memory fix (GHSA-q3fv-x8vg-qqm4, 0.71.0), artifact path fix
(GHSA-mcj4-mphf-j9ff, 0.71.1) and plugin path fix
(GHSA-8rc5-4fr6-64pw, 0.72.0). No installer action, plugin or floating CLI tag.

For pin review only, repeat the following in a new private directory with
`uvx` and Python 3.13 available. The verifier and its dependencies are a
separate trust input. Routine installation uses the reviewed hashes in
[trivy-cli.sh](../../scripts/trivy-cli.sh) and needs neither tool.

```sh
(
  set -eu
  umask 077
  cd "$(mktemp -d)"
  v=0.77.0
  url="https://github.com/aquasecurity/trivy/releases/download/v$v"
  list="trivy_${v}_checksums.txt"
  for file in "$list" "$list.sigstore.json"; do curl -fsSL "$url/$file" -o "$file"; done
  uvx --python 3.13 --from sigstore==4.2.0 sigstore verify identity \
    --cert-identity "https://github.com/aquasecurity/trivy/.github/workflows/reusable-release.yaml@refs/tags/v$v" \
    --cert-oidc-issuer https://token.actions.githubusercontent.com --bundle "$list.sigstore.json" "$list"
  for platform in macOS-ARM64 Linux-64bit; do
    file="trivy_${v}_$platform.tar.gz"
    curl -fsSL "$url/$file" -o "$file"
    grep "  $file$" "$list" | shasum -a 256 -c -
    tar -xzOf "$file" trivy | shasum -a 256
  done
)
```

Expect Sigstore OK for the exact workflow/tag, two archive OKs and two
binary digests. Compare against release asset SHA-256 metadata and the
installer. Any discrepancy stops the update. A signature authenticates
the publisher, it cannot rule out compromise of that workflow. Check
[CI](../../.github/workflows/ci.yaml) SHA pins against upstream commits,
action.yml, bundled JS and runtime downloads. Checkout 7.0.1, cache 6.1.0
and upload-artifact 7.0.2 are bundled Node 24 actions without nested
composite actions. Review bundled dependencies again on updates. Existing
chart and tool downloads keep their own integrity checks. Pinning does
not freeze the runner OS, package indexes or vulnerability data.

### Compare live and declared images

Only the following inventory step needs the running lab. It checks the
dedicated Docker engine, client and context without switching defaults.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
kubectl config current-context
make image-inventory
jq -r '.reports[] | select(.platform) | [.ref,.platform,.config,(.owners|join(","))] | @tsv' .local/security.json
```

Expect `k3d-project2027`, three Linux ARM64 nodes, then namespace, owner
(often a ReplicaSet), node, container, requested ref, runtime image and
imageID. The final rows identify the K3d node and proxy containers.
Include init containers, ephemeral containers, completed Jobs and sidecars.
An index selects a platform manifest which references a config and layers.
Never substitute a config hash for a pull digest. Compare the imageID
repository digest with the requested index and any reported config hash
with Trivy's config. For each index inspect the child separately, for example

```sh
ref=$(jq -er '.reports[].ref | select(startswith("docker.io/library/nginx:"))' .local/security.json)
docker --context colima-project2027 manifest inspect "$ref" |
  jq -er '.manifests[] | select(.platform.os=="linux" and .platform.architecture=="arm64") | .digest'
docker --context colima-project2027 image ls --digests --filter reference='ghcr.io/k3d-io/*'
```

Reconcile mutable packaged tags with [system observations](../../environments/local/system-images.yaml)
after any upgrade or recreation. Record each actual digest, review drift
and rescan before accepting it. The file supplies CI inputs only. Never
override K3s controllers or proxy tags independently of supported releases.
Other targets come from the K3d config, manual lab, validated Kustomize
and Helm outputs including Prometheus and Alertmanager custom resources
and the Operator's reloader argument. The scanner rejects floating refs,
deduplicates digests and selects linux/arm64 even on x86 runners. This
repository has no Dockerfile, published build or AMD64 deployment target.
When adding another target, resolve and scan each final artifact per
platform, key results by digest and platform, and verify the returned
architecture before promotion.

### Security gate and reports

The [CI workflow](../../.github/workflows/ci.yaml) keeps both protected
names and read-only contents access. Every push still validates manifests
and runs Gitleaks. PR merge results, Monday 05:23 UTC and manual runs also
scan all digests, including changed references. Check **Actions → CI →
Kubernetes schemas** and the job summary. No deployment credentials,
registry login, write token or SARIF upload. Code scanning API access
required authentication during review. Use the seven-day
`trivy-linux-arm64` artifact instead. Treat repository readers as the
audience, including public readers who sign in. The allowlist drops raw
matches, code excerpts, messages, environment and history. Keep local
`.local/security.json` private. Never upload raw scanner output or renders.

1. Stop on a scanner, database, architecture, schema, render, missing
   report or artifact error. Never interpret stale output as a pass.
2. Block every image secret match pending private investigation, including
   external images. Gitleaks owns Git history and staged diffs. Confirm
   scope with the owner, arrange rotation and replacement if exposed,
   and verify with redacted rescans. Obtain approval before revocation or
   any history rewrite. Never include values in a ticket.
3. Block fixable critical dependency and explicitly managed image findings
   immediately. K3s/K3d **observations** have no independent deployment
   selector here. Track and escalate their complete findings separately
   through the platform release process. The gate still covers the pinned
   K3s node image. This boundary grants no vulnerability exception.
4. Review unfixed criticals immediately, then reachable highs, EOL systems
   and other findings. Existing RBAC, Pod Security, networking, schema and
   credential policies still block independently. Triage Trivy configuration
   warnings against those controls. After assigning owners and verifying
   fixes for the high backlog, propose blocking new fixable highs in a
   reviewed policy change. Keep reporting every severity and fix status.

```sh
jq -r '.reports[] | .ref as $r | .vulnerabilities[] |
  select(.Severity=="CRITICAL") | [$r,.VulnerabilityID,.PkgName,.InstalledVersion,.Status,.FixedVersion] | @tsv' .local/security.json
jq '.reports[] | select(.ref=="renders") | .misconfigurations' .local/security.json
```

A CVE identifies a disclosed vulnerability. CWE classifies the weakness.
CVSS scores technical severity. EPSS estimates exploitation probability in
the next 30 days. Compare current vendor status, [FIRST EPSS](https://www.first.org/epss/)
and [CISA KEV](https://www.cisa.gov/known-exploited-vulnerabilities-catalog)
with the actual binary, architecture, enabled feature, reachable inputs,
privileges and blast radius. A package fix may precede any rebuilt image.
Record the evidence date and unknowns. No EPSS threshold drives the gate.

### Exceptions and recovery

No exceptions are approved. Propose a reviewed change to the optional
`environments/local/trivy-exceptions.json` array only after independent
approval. Each object needs `id` (one CVE), `digest` (full sha256 index),
`purl` (exact installed package URL), `kind` (`false-positive` with proof or
`accepted-risk` for a real exposure), `justification`, `risk`, `controls`,
`owner`, independent `approver`, `status` (`approved`), `tracking`,
`expires` (YYYY-MM-DD, invalid from midnight UTC) and `remediation`.
Reviewers must verify approval against the linked record. Text fields
cannot establish identity. No wildcards or severity exclusions. The full
report always runs without an ignore file. A second pass generates a
temporary [Trivy YAML rule](https://trivy.dev/docs/latest/configuration/filtering/)
for just that digest and verifies the exact result difference. Remove
obsolete records and rerun. Secrets cannot use this path.

The [scanner](../../scripts/trivy.rb) requests Aqua's schema-2 DB from
GHCR with the official GCR mirror fallback once per run. Trivy handles
OCI integrity and update checks. Trusted publishers and TLS remain
necessary. CI caches only public DB data by UTC day. Local runs reuse
`.local/trivy-cache`. Check `jq . .local/trivy-cache/db/metadata.json`.
Require UpdatedAt within 48 hours with five minutes of clock tolerance
even on cache hits. NextUpdate guides refresh. DownloadedAt never renews
old data. A delayed upstream build can stop the gate. No Java archives
required the separate Java index in this baseline. If introduced, verify
the [schema-1 sources](https://trivy.dev/docs/latest/configuration/db/)
and add explicit freshness checks before relying on Java coverage.

For 429s back off and retry after the registry window. Check disk space,
clock, HTTPS and upstream DB build status. For a corrupt cache, after
scans stop, move it aside with `mv .local/trivy-cache "$(mktemp -d)/cache"`,
then rerun installation and validation. Keep the old copy private until
verified. For a failed checksum, investigate the pin and signed list
before reinstalling. To roll back the integration, revert through a PR,
restore the prior checks and verify both job names. Restore a previously
trusted scanner only after advisory review. No platform backup or context
change is needed for scanning. No live mutation belongs in recovery.

## Initial ARM64 baseline

On 2027-01-02 Trivy 0.77.0 used the 2026-12-31 07:08 UTC database.
All 21 distinct Pod imageIDs matched. K3s and the proxy were running
in Docker, K3d tools was cached and BusyBox was a manual lab input.
Index, Linux ARM64 child and config are SHA-256 **prefixes** for comparison
only. Use the full report and registry for pins. Counts are package/target
occurrences in critical/high/medium/low/unknown order, then with/without
a listed fix. Replicas are counted once.

| Image and tag where specified | Index | ARM64 | Config | C/H/M/L/U | Fix/no fix |
| --- | --- | --- | --- | --- | --- |
| mirrored-coredns-coredns:1.15.0 | 0a9d8c8ddf34 | 3fcf76a17b93 | 4159586e8ac9 | 0/19/11/0/5 | 32/3 |
| klipper-helm:v0.14.2-build20261207 | 16eb9e59f826 | 1e59ba32677a | 1a2492164ce1 | 0/22/10/2/0 | 34/0 |
| k3d-proxy:5.9.0 | 7be40abfeb6a | 005e00e0ee3e | 1cf6e249ae3b | 9/219/225/83/2 | 536/2 |
| k3d-tools:5.9.0 | c57abce697e6 | 04178c950623 | fb7a43edeeef | 0/42/48/46/0 | 132/4 |
| klipper-lb:v0.4.18 | fb8981e8c235 | 922ab25aaaf0 | 933d964f2a40 | 0/6/4/2/0 | 12/0 |
| local-path-provisioner:v0.0.38 | fda898fc8224 | aa17739de63d | 2a7d9176ef86 | 0/6/2/0/0 | 8/0 |
| mirrored-metrics-server:v0.9.1 | 9b0ba1926e1d | 4d400733c584 | 9edf12f63afc | 0/12/18/3/1 | 34/0 |
| mirrored-library-traefik:3.8.1 | e7db1d52872c | fa2ec494851c | 4add254ef21d | 0/19/38/13/0 | 70/0 |
| k3s:v1.37.4-k3s1 | df13d70f3ae9 | b4ed38822387 | 1604b24a03d4 | 0/10/16/2/1 | 24/5 |
| loki | 4c86f2ad5003 | a9d83124c7e1 | 18be97919805 | 0/5/22/0/0 | 27/0 |
| nginx:1.30.9-alpine | 83cc137be609 | 5cb308c346c6 | 894d1b515cd2 | 0/9/7/3/0 | 19/0 |
| busybox:1.37.0-glibc | 555de78fa64c | 049bef498eca | a820ce839666 | 0/0/0/0/0 | 0/0 |
| sealed-secrets-controller:0.41.2 | e63ec6ec2b12 | 1d6f74df5ed3 | cec9a0ca26ae | 0/7/4/0/2 | 13/0 |
| argocd:v3.6.7 | a7a33ec4006a | c98105d4e094 | 392b56624a44 | 1/34/188/9/3 | 158/77 |
| redis:8.6.4-alpine | 2cc044fc5a07 | 8767d84b0adc | bc7388e40963 | 0/24/23/25/0 | 72/0 |
| alloy | b209f37fad44 | 4fcc7e19b6b0 | c99a2cd8c4c9 | 0/3/70/5/0 | 39/39 |
| tempo:3.1.2 | 9864b014568a | 89a68dff5668 | 6d86a695c11a | 0/8/21/0/3 | 32/0 |
| node-exporter:v1.13.1-distroless | dbc46b5381ae | e75a2d5f4bb0 | 98d061087983 | 0/6/2/0/1 | 9/0 |
| kube-rbac-proxy:v0.23.1 | c280684dd237 | 932be6bae131 | d3c2a8089e69 | 0/7/10/0/1 | 18/0 |
| grafana:13.4.1-distroless | f7c88e29d25c | 1dac087f6883 | 2d58df057a1d | 0/85/127/0/0 | 212/0 |
| kube-state-metrics:v2.21.0 | f087de8d12aa | 081d17a6630e | e8607e8e1f3c | 0/0/4/0/0 | 4/0 |
| prometheus-operator:v0.96.0 | a723905fc35f | 25271ce784a0 | c803aaae5274 | 0/0/7/0/0 | 7/0 |
| prometheus-config-reloader:v0.96.0 | 02d6d5a3370d | f28674a7119a | 89bb135f547d | 0/0/0/0/0 | 0/0 |
| alertmanager:v0.35.1-distroless | 5d57a25a99ac | 52f7c1851332 | e0c0dba7e5df | 0/14/20/0/2 | 36/0 |
| prometheus:v3.17.0-distroless | 733d21052814 | 66d00b2c31f0 | aece94d6f5e2 | 0/12/11/0/0 | 23/0 |

K3s owns CoreDNS, the Traefik installer, ServiceLB, storage provisioner,
metrics server and Traefik. K3d owns node lifecycle and the proxy.
Argo chart 10.21.1 owns controller, server, repo server, copyutil, Redis
and hook inputs. Stack 96.14.0 supplies the Operator, reloader (init and
sidecar), Prometheus, Alertmanager, node exporter and RBAC proxy, Grafana
and kube-state-metrics. Loki 22.8.4 and Alloy 1.17.0 select digest-only
images matching 3.7.11 and v1.23.0. Tempo 3.2.2 and Sealed Secrets 2.22.0
supply the other controllers. Nginx comes from the application Kustomization.

* 25 images, 2 with critical and 21 with high findings. 1,681 occurrences
  across 544 advisory IDs, 751 OS and 930 Go binary findings. Totals were
  10/569/888/193/21. Vendor data marked 1,551 fixed and 130 affected.
  No image secret matches or detected EOL flags. OS unknown for BusyBox,
  K3s, local-path, Operator and reloader. BusyBox yielded no package targets.
  Absence of findings cannot establish coverage of static or bundled code.
* No supported Python, Java, Node or Go dependency inputs were detected
  in Git. Zero dependency targets is a coverage limit. No Terraform roots
  or local Helm application charts yet. Raw source checks found 8 high,
  18 medium and 5 low. Eight render files added 2 high, 30 medium and
  27 low. Source and rendered findings overlap.
* Review networking write grants against the RBAC audit. Node exporter
  needs host networking and mounts for interface and node metrics. Alloy
  uses group 0 for log access as a non-root UID. Retain the read-only log
  mount, NetworkPolicies, token restrictions and proxy TLS. Review the
  Argo copyutil resource budget and Secret roles on chart updates.
  The argocd-cm sensitive-key alert identified application.instanceLabelKey,
  a tracking label, with no exposed credential. No alert was suppressed.
  Recheck actual root, capabilities, escalation and host access with
  `make pod-security` and identities with `make rbac-audit`.
* A sequential cold image pass took 99 seconds with about 324 MiB peak
  scanner RSS. A warm full security pass took 80 seconds including charts.
  Database and analysis cache used about 1.9 GiB on the Mac. Local
  verification included signed checksums, native exception replay,
  expiry and failure tests, redacted Gitleaks and live inventory.
  No live upgrade or end-to-end restore was attempted.

### Remediation queue

1. Escalate K3d proxy 5.9.0 to the platform maintainer. Two critical
   OpenSSL 3.5.4-r0 matches for CVE-2026-31789 list 3.5.6-r0 and describe
   32-bit exposure. This lab is 64-bit. Seven more affect bundled confd,
   including grpc-go 1.21.0 (CVE-2026-33186, fix 1.79.3) and Go 1.16.5.
   Verify actual feature use. The 2026-12-31 KEV match CVE-2026-125350
   concerns Chromium XML. Trivy mapped it to libxslt 1.1.43-r3 with r4
   available. No evidence established exploitation in this proxy.
   Keep loopback bindings. No newer [stable K3d](https://github.com/k3d-io/k3d/releases)
   was available. Changing the proxy risks API and ingress interruption.
2. Argo CD 3.6.7 contains grpc-gateway 1.16.0
   ([CVE-2026-37236](https://github.com/advisories/GHSA-6gx8-r37x-4vw8)).
   Check reliance on method-based upstream authorisation, retain login
   and restricted ingress. No v1 fix listed. Chart 10.21.2 still uses
   3.6.7. Watch for a vendor rebuild. Assess CRDs, RBAC, memory and
   reconciliation before any controller rollout.
3. Review [Redis 8.6.10](https://github.com/redis/redis/releases/tag/8.6.10)
   for the Argo cache. It includes an ACL fix. The current 8.6.4 Alpine
   image also has libcrypto3 3.5.7-r0 (CVE-2026-107494, fix 3.5.10-r0).
   The same ECR repository at
   `sha256:5624857f9a20b7d187dcf8d14b2aa7a5e4bf853ffb8658ceb83b6dfa74d6ab22`
   scanned as 8.6.10 ARM64 with 9 high, 6 medium and 3 low, down from
   72 total with 24 high. The pinned chart rendered the replacement
   offline. Retest authentication, cache warmup and the 200m/128Mi limit.
   A restart can delay reconciliation. No upgrade was approved or applied.
4. Prioritise externally reachable routes and controllers with write access.
   Grafana 13.4.1 has 85 highs. Nginx 1.30.9 Alpine has nine busybox-family
   highs including CVE-2026-124747 (1.37.0-r31 to r35). Check actual applet
   use. Neither reviewed patch line offered a newer matching tag. Track
   vendor rebuilds for Go stdlib and x/net including CVE-2026-97044.

Before changing any pin, review upstream notes, chart support and actual
resources, rerun the scan against the exact candidate, compare renders
and request approval for critical changes. Follow [Argo recovery](argocd.md)
and [monitoring recovery](monitoring.md) for backups, persistent state
and rollback. After authorised rollout compare live IDs and run
`make status argocd-status monitoring-status logging-status tracing-status`.
Require Ready nodes, Synced/Healthy applications, ingestion and recent
traces. Revert the pin via the owning delivery path if checks regress.
