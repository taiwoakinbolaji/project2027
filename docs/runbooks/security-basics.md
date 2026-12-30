# Security basics on project2027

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
