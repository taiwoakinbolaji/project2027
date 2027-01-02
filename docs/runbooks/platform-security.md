# Platform security

Review identities, Pod settings, network isolation and overall readiness of
the running lab. To practise with disposable objects use the
[security lab](../labs/security-basics.md). Encrypted credentials and image
scans have their own runbooks for [Sealed Secrets](sealed-secrets.md) and
[vulnerability management](vulnerability-management.md).

Work in one macOS zsh terminal from the checkout root. Run
[Select the target](../labs/workload-basics.md#select-the-target) first. It defines
`lab_api`, `workload`, `client`, `governance` and `lesson`. Require `colima-project2027`,
`~/.kube/project2027.yaml`, `k3d-project2027` and three Ready nodes.
Stop on unexpected results.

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
| Nginx on platform-lab/default | None. Two replicas have automount disabled. The optional [reader](../labs/security-basics.md#grant-only-pod-reads) is absent. Never grant its role to default. |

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

Use the [dedicated lab helpers](../labs/workload-basics.md#select-the-target) from
the checkout root. This assessment requires no scratch namespace or test
deployment. For level definitions and mode behaviour see
[Pod Security Standards](../labs/security-basics.md#compare-pod-security-standards).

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
defaults. See [field explanations](../labs/security-basics.md#reuse-hardened-pod-specs) for why the lab
drops capabilities, prevents privilege gain and separates writable mounts.

| Owner and component | Observed need, impact and mitigation |
| --- | --- |
| GitOps Nginx | 101:101, [bounded scratch](../labs/workload-basics.md#what-the-manifests-teach) for PID and cache. No host access. The manual client and storage demo use 65534:65534. |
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
[incident response](reliability.md#incident-response) for sync failures,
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

## Platform network isolation

Use the [dedicated lab helpers](../labs/workload-basics.md#select-the-target)
from the root in zsh. No scratch namespace is required. The
[communication matrix](../architecture/kubernetes-cluster.md#network-isolation-and-required-flows)
explains ownership and exceptions. For an isolated label experiment
see [the manual lab](../labs/security-basics.md#observe-network-isolation).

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
the [existing remediation queue](vulnerability-management.md#remediation-queue). No live approval,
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
  Compare live checks with the [rollout record](../records/2027-01-02-security-pilot.md).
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
