# Workload basics on project2027

This optional exercise uses `platform-lab` on the dedicated cluster.
Nginx has no persistent data or public endpoint. Check `make argocd-status`
first if GitOps is installed. When the `nginx` Application exists, use
[GitOps auto-sync](../runbooks/argocd.md#verify-auto-sync) for deployment and
restoration. Limit this guide to read-only inspection and connectivity checks
until a deliberate ownership handover. Skip direct apply, mutation and cleanup.
The [storage lab](storage-basics.md) can leave persistent claims here.
If you ran [security basics](security-basics.md), [revoke the reader](security-basics.md#revoke-the-reader)
before a namespace reset.
Run one block at a time from the checkout root in macOS zsh. Stop at any
unexpected result.

| Sections | On a lab where Argo CD manages Nginx |
| --- | --- |
| Inspect, networking, G and platform measurements | Safe to run. Networking adds one temporary client Pod. |
| A–F, namespace governance and scheduling | Skip the steps that change Nginx. Self-healing reverts them and can hide the result. |
| Deploy and clean up | Skip. They compete with Argo CD for ownership. |

On a lab without Argo CD, sections A–G are manual. Run A–F separately, except
that C leads directly into D. Take the first [platform measurement](#measure-the-platform-before-and-after)
**before** deployment.
After setup, [namespace governance](#namespace-governance), [scheduling](#scheduling-lab)
and [networking](#networking-and-ingress) each start at two healthy replicas.

## Select the target

Use the [tested tools and running lab](../runbooks/infrastructure-setup.md#4-verify-and-recover).
The functions below always select the private client file and context.
`workload` also fixes the namespace. Repeat this block in any new terminal.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
lesson=applications/nginx
governance=environments/local/platform-lab
policies=(-f "$governance/namespace.yaml" -f "$governance/limitrange.yaml" -f "$governance/resourcequota.yaml")
client=tests/kubernetes/network-client.yaml
selector='app.kubernetes.io/name=nginx,app.kubernetes.io/instance=workload-basics'
lab_api() { kubectl --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 "$@"; }
workload() { lab_api --namespace=platform-lab "$@"; }
make status
lab_api get namespace platform-lab --ignore-not-found --show-labels
```

Require engine `colima-project2027`, API `https://127.0.0.1:6445` and three
Ready nodes. First use expects no matching namespace. Stop if it exists
unless you can confirm it is your own retained exercise. Never adopt a
shared namespace. For targeting errors use [client checks](../runbooks/k3d.md#missing-kubernetes-context).

## What the manifests teach

Follow the [controller sequence](../architecture/kubernetes-cluster.md#control-plane-and-workers)
while reading the [Kustomize inputs](../../applications/nginx/).

- **Namespace and labels.** The v1 Namespace scopes names and cleanup.
  Kustomize sets the namespace and applies the name and instance labels
  to resources, the pod template and both selectors. Labels describe
  objects. Selectors match all specified pairs. Render the directory with
  `-k` since the individual workload files depend on these transformations.
- **Deployment, ReplicaSet and Pod.** The apps/v1 Deployment owns rollout
  history. Its ReplicaSet keeps two copies of the template running. Each
  Pod has its own IP and one Nginx container. Pod IPs can change.
  `maxUnavailable: 0` keeps both replicas available during a normal update
  and `maxSurge: 1` allows one extra while new pods become ready.
- **Service.** The v1 ClusterIP Service provides stable in-cluster DNS
  `nginx.platform-lab.svc.cluster.local` and TCP port 80. Its `targetPort`
  resolves the container's named `http` port to 80. The EndpointSlice
  controller tracks matching pod addresses and readiness.
- **Ingress.** The [networking.k8s.io/v1 rule](../../applications/nginx/ingress.yaml)
  uses the existing `traefik` class. Its entry point annotation limits the
  route to `web` (HTTP). The Host must match `nginx.lab.test`. The Prefix
  path `/` covers all paths on that host and selects Service `nginx`
  port 80. Nginx still decides which files exist. No TLS or DNS changes.
- **Image.** The baseline uses official stable Nginx 1.30.9 on Alpine.
  Exercise C uses mainline 1.31.11 on Alpine. On 28 December 2026 both
  [official builds](https://github.com/docker-library/official-images/blob/master/library/nginx)
  and their Docker Hub indexes ([stable](https://hub.docker.com/v2/repositories/library/nginx/tags/1.30.9-alpine),
  [mainline](https://hub.docker.com/v2/repositories/library/nginx/tags/1.31.11-alpine))
  listed Linux ARM64 and AMD64. The version identifies the build and
  the index digest pins its contents across both architectures.
- **Isolation.** Both images provide UID/GID 101. The pod runs non-root
  with runtime-default seccomp and no mounted API token. The container
  drops all capabilities, prevents privilege escalation and uses a
  read-only root filesystem. A [pod-local sysctl](https://kubernetes.io/docs/tasks/administer-cluster/sysctl-cluster/)
  lowers the unprivileged port threshold to 80 in this pod's network
  namespace. No host setting changes. Group 101 gets writable `emptyDir`
  scratch space for PID files in `/run` (1 MiB) and Nginx temporary files
  in `/var/cache/nginx` (16 MiB). Data disappears with the pod.
- **Resources.** The scheduler accounts for 50m CPU and 32 MiB memory
  per pod. The kernel can throttle CPU at 200m and kill the container
  under memory pressure at its 64 MiB limit. These are starting values
  for a static page. Measure them in G before tuning.

The kubelet sends [HTTP probes](https://kubernetes.io/docs/concepts/workloads/pods/probes/)
directly to the pod's `/` on `http`. Codes 200–399 succeed.

| Probe | Period / timeout / consecutive failures | Effect |
| --- | --- | --- |
| Startup | 2s / 1s / 15 | Gates the other probes for up to roughly 30s. Persistent failure triggers a restart. |
| Readiness | 3s / 1s / 2 | Marks the pod unready and excludes it from normal Service traffic. A success restores eligibility. |
| Liveness | 10s / 2s / 3 | Restarts an unhealthy container. Startup checks run again. |

## Validate without deploying

```sh
yamllint "$lesson" "$governance" "$client"
lab_api create --dry-run=client --validate=strict "${policies[@]}" -o name
lab_api kustomize "$lesson"
workload apply --dry-run=client --validate=strict -k "$lesson" -o name
workload create --dry-run=client --validate=strict -f "$client" -o name
```

Expect a Namespace, ResourceQuota and LimitRange from the three policy
files. Kustomize renders only the Service, Deployment and Ingress.
The separate client should print `pod/network-client`.
Check the rendered defaults, surge capacity, selectors, named ports
and probes. Expect `true`. If it fails, compare those fields in the render
before proceeding.

```sh
{
  lab_api create --dry-run=client "${policies[@]}" -o json
  workload create --dry-run=client -k "$lesson" -o json
} |
  jq -se 'map({key:.kind,value:.}) | from_entries |
    .Deployment.spec as $d | .Service.spec as $s |
    .Ingress.spec.rules[0] as $rule | $rule.http.paths[0] as $path |
    .LimitRange.spec.limits[0] as $defaults |
    $d.template.spec.containers[0] as $c |
    .ResourceQuota.spec.hard as $budget |
    $defaults.type == "Container" and $defaults.defaultRequest == $c.resources.requests and
    $defaults.default == $c.resources.limits and
    ($budget.pods | tonumber) >= ($d.replicas + $d.strategy.rollingUpdate.maxSurge) and
    $s.selector == $d.selector.matchLabels and
    $s.selector == $d.template.metadata.labels and ($s.selector | length) > 0 and
    .Ingress.metadata.namespace == .Service.metadata.namespace and
    .Ingress.spec.ingressClassName == "traefik" and $rule.host == "nginx.lab.test" and
    $path.path == "/" and $path.pathType == "Prefix" and
    $path.backend.service.name == .Service.metadata.name and
    $path.backend.service.port.number == $s.ports[0].port and
    $s.ports[0].port == 80 and $c.ports[0].containerPort == 80 and
    $s.ports[0].targetPort == $c.ports[0].name and
    ([$c.startupProbe,$c.readinessProbe,$c.livenessProbe] |
      all(.httpGet.port == $c.ports[0].name and .httpGet.path == "/"))'
```

On a **fresh cluster**, run only the first server dry run below if the
namespace is absent. A dry run never creates it. Defer namespaced checks
until [namespace preparation](../runbooks/argocd.md#prepare-namespace-governance).
Expect the Namespace, two governance resources and three application
resources to pass separately. The temporary client must have a free name
and room under quota. Stop if it already exists.

```sh
lab_api apply --dry-run=server --validate=strict -f "$governance/namespace.yaml"
workload apply --dry-run=server --validate=strict -f "$governance/limitrange.yaml" -f "$governance/resourcequota.yaml"
workload apply --dry-run=server --validate=strict -k "$lesson"
workload create --dry-run=server --validate=strict -f "$client"
```

Dry runs test admission. Scheduling, HTTP routing, diagnostic traffic,
failure tests and cleanup are separate exercises.

## Measure the platform before and after

```sh
platform_sample() {
  date -u
  lab_api top nodes
  lab_api --namespace=kube-system top pods --sum
  colima ssh --profile project2027 -- free -m
}
platform_sample
```

Record three samples about 30 seconds apart now. Repeat `platform_sample`
at two steady replicas before A and after cleanup. Compare the ranges of
node CPU, system pod totals and guest available memory. Use the same
[VM CPU measurement](../runbooks/k3d.md#inspect-node-resources-and-metrics) each time.
Metrics Server samples kubelets. Cache warming and normal variation can
hide a small idle workload. If samples are absent or stale, check the
Metrics API there. Compare with the [shared VM baseline](../architecture/kubernetes-cluster.md#initial-health-baseline).
Avoid summing overlapping layers. Sampling is read-only. Cleanup restores
the workload-free comparison point.

## Deploy manually

Only for an independent exercise without an Argo CD owner, follow
[namespace preparation](../runbooks/argocd.md#prepare-namespace-governance) first.
Return here before registering any Application.

Inspect existing policies and workloads. Stop for unexpected owners or
additional policies. Multiple LimitRanges can supply conflicting defaults.
Confirm the default Traefik class and no other route for this host.
Dry-run the three Nginx objects before applying them.

```sh
lab_api get ingressclass traefik
lab_api get ingress -A
workload get resourcequota,limitrange,deployment,pod,service
workload apply --dry-run=server --validate=strict -k "$lesson"
```

```sh
restore_workload() {
  workload apply -k "$lesson" &&
    workload rollout status deployment/nginx --timeout=180s
}
restore_workload
```

Expect two available replicas. If an initial pod creation reports unknown
quota usage, wait for quota status to populate and the ReplicaSet to retry.
Use `restore_workload` after each experiment to reconcile the declared
fields. It leaves separately created objects alone. Check for drift with
`workload diff -k "$lesson"` (0 clean, 1 differences, larger values
indicate errors). Review unexpected differences before applying anything.

## Inspect and reach the application

```sh
workload get deployment/nginx -o wide
workload get replicasets -l "$selector"
workload get pods -l "$selector" -o wide --show-labels
workload get service/nginx -o wide
nginx_endpoints() {
  workload get endpointslices -l kubernetes.io/service-name=nginx -o json |
    jq -r '.items[].endpoints[]? | [.targetRef.name,.addresses[0],.conditions.ready] | @tsv'
}
nginx_endpoints
workload logs -l "$selector" -c nginx --prefix --tail=10
workload events --for deployment/nginx
workload get events --sort-by=.metadata.creationTimestamp
```

- Expect 2/2 available, one active ReplicaSet, two Ready pods and two
  ready endpoint addresses matching their pod IPs. Older zero-replica
  sets preserve rollback history. The NODE column shows placement.
  Two replicas can share one node.
- For a Pending pod, inspect scheduling events and available requests.
  For `ImagePullBackOff`, check registry access and the pinned index.
  For a crash, review logs for bind or writable-directory errors before
  changing security settings. A warning about the Nginx `user` directive
  under a non-root master can be harmless if the probes pass.
- Deployment events show scaling. Namespace events also capture ReplicaSet
  and kubelet errors. If endpoints are empty, check labels and readiness.

```sh
workload port-forward --address=127.0.0.1 service/nginx 18080:80
```

Leave this running. In a second terminal run the following command.

```sh
curl --noproxy '*' --fail --max-time 5 http://127.0.0.1:18080/
```

Expect the Nginx welcome page. Port forwarding selects a backing pod
through the API. It does not test ClusterIP forwarding or load balancing.
Stop with Ctrl-C before the exercises. If the port is busy choose another
local port in both commands. Reconnect if the selected pod disappears.
Collect the second [platform measurement](#measure-the-platform-before-and-after) and run G now.

## Networking and ingress

Follow [target selection](#select-the-target), [validation](#validate-without-deploying)
and [manual deployment](#deploy-manually) first. Reuse `workload`, `lab_api`,
`selector`, `client` and [nginx_endpoints](#inspect-and-reach-the-application)
in the same terminal. Stop other experiments. Trace the [traffic diagram](../architecture/kubernetes-cluster.md#trace-a-request)
one hop at a time. The only macOS destinations here are loopback addresses.

### Verify the route from macOS

Start with the [port-forward test](#inspect-and-reach-the-application).
A welcome page on 18080 confirms one selected pod can respond through the
API tunnel. Stop forwarding with Ctrl-C. Then inspect the actual HTTP route.

```sh
workload describe ingress nginx
workload get service nginx -o json | jq '{type:.spec.type,selector:.spec.selector,ports:.spec.ports}'
workload get pods -l "$selector" -o wide --show-labels
nginx_endpoints
```

Expect class `traefik`, host `nginx.lab.test`, path `/` and backend
`nginx:80`. Match the Service selector with the pod labels and both
ready addresses with the pod IPs. Ingress status may show Docker node IPs.
Use the existing K3d mapping from the Mac. Check [loopback listeners](../runbooks/k3d.md#verify-readiness-and-ingress)
before proceeding. Leave port 8443 and certificate handling unchanged.

```sh
local_http() { curl -q --noproxy '*' --max-time 5 -sS -i "$@"; }
local_http http://127.0.0.1:8080/
local_http -H 'Host: nginx.lab.test' http://127.0.0.1:8080/
local_http --resolve nginx.lab.test:8080:127.0.0.1 http://nginx.lab.test:8080/
local_http -H 'Host: unmatched.lab.test' http://127.0.0.1:8080/
```

Expect 404, 200, 200, 404 in an otherwise empty lab. The matching requests
should return the Nginx welcome page. The first and last lack a matching
host. The second sets the HTTP Host directly. The third maps a name and
port for this curl invocation only. No hosts file or public resolver is
involved. The helper ignores curl configuration and proxies. A connection
error occurs before HTTP routing. See [fault isolation](#isolate-network-failures).

### Check capacity and start one client

The [client manifest](../../tests/kubernetes/network-client.yaml) stays
outside Kustomize. The [BusyBox 1.37.0 glibc index](https://hub.docker.com/v2/repositories/library/busybox/tags/1.37.0-glibc)
was verified for Linux ARM64 and AMD64. The digest pins both variants.
The unprivileged client needs no API token, capabilities or writable
root filesystem. Service environment variables are disabled to exercise
DNS. It sleeps for 20 minutes with no restart. Delete the object even
after it completes.

```sh
workload get resourcequota,limitrange
workload describe resourcequota lab-budget
workload describe limitrange container-defaults
workload get pods -o wide
workload get pod network-client --ignore-not-found -o name
```

Proceed only with two Ready Nginx pods, an unused client name and
[verified policies](#inspect-the-budget). Require one free pod slot,
10m/8Mi request headroom and 50m/32Mi limit headroom. Expected totals
with the client are three pods, 110m/72Mi requests and 450m/160Mi limits.
Stop on missing policies or insufficient capacity. Dry-run the actual
pod in this namespace before creating it.

```sh
workload create --dry-run=server --validate=strict -f "$client"
```

Only after success, manually create the pod. If creation fails, do not
reuse or delete a namesake.

```sh
workload create -f "$client"
workload wait --for=condition=Ready pod/network-client --timeout=120s
workload get pods -o wide
workload describe resourcequota lab-budget
```

Required pod anti-affinity places the client away from Nginx hostnames
at scheduling time. Verify the NODE column before claiming a cross-node
test. If no host is eligible, use `workload describe pod network-client`
and [scheduling diagnostics](#diagnose-missing-replicas). Remove the
client and restore the two-replica baseline. Leave node settings alone.

### Trace pod IPs, Services and DNS

```sh
net_exec() { workload exec network-client -- "$@"; }
net_http() { net_exec wget -Y off -T 5 -S -O - "$@"; }
nginx_endpoints
pod_ip=$(workload get endpointslices -l kubernetes.io/service-name=nginx -o json |
  jq -er '[.items[].endpoints[]? | select(.conditions.ready==true) | .addresses[0]][0] // empty')
svc_ip=$(workload get service nginx -o jsonpath='{.spec.clusterIP}')
net_http "http://${pod_ip:?No ready endpoint}:80/"
net_http "http://${svc_ip:?No ClusterIP}:80/"
```

The first HTTP 200 tests pod-to-pod traffic over Flannel using a current
ready address. The second tests ClusterIP forwarding through kube-proxy.
Each can reach a different Nginx replica. Re-read addresses after a rollout.
If the first works and the second fails, inspect Service ports, EndpointSlices
and [node rules](../runbooks/k3d.md#trace-the-network-layers).

```sh
net_exec cat /etc/resolv.conf
net_exec nslookup nginx.platform-lab.svc.cluster.local.
net_http http://nginx/
net_http http://nginx.platform-lab.svc.cluster.local/
```

Check the DNS server against `lab_api -n kube-system get service kube-dns`
and look for `platform-lab.svc.cluster.local` in the search list. The absolute
name with a trailing dot should resolve to the Service IP. Both GETs should
return 200. The short name relies on namespace search. Another namespace
can use the fully qualified name. This cluster DNS name is independent of
the external HTTP Host rule.

### Compare NodePort and LoadBalancer

Reuse Traefik's existing LoadBalancer Service. Inspect the two web ports
and discover the current HTTP NodePort and first advertised node address.

```sh
lab_api -n kube-system get service traefik -o wide
web_nodeport=$(lab_api -n kube-system get service traefik -o json |
  jq -er '.spec.ports[] | select(.name=="web") | .nodePort // empty')
lb_ip=$(lab_api -n kube-system get service traefik -o json |
  jq -er '.status.loadBalancer.ingress[0].ip // empty')
lab_api get nodes -o wide
```

Confirm the advertised address equals a lab node's InternalIP and the
NodePort exists. Stop if either check fails. Run **inside the client**
through these helpers, never against a remote address from the Mac.

```sh
net_http --header 'Host: nginx.lab.test' "http://${lb_ip:?}:${web_nodeport:?}/"
net_http --header 'Host: nginx.lab.test' "http://${lb_ip:?}:80/"
```

Both paths should reach Traefik and return the welcome page. The first
enters via the allocated NodePort. The second uses the load-balancer VIP
and ordinary HTTP port. K3d nodes live inside Colima. A NodePort does
not automatically publish a macOS listener. The Mac uses 8080. If only
one path works, compare the [proxy rules and ServiceLB configuration](../runbooks/k3d.md#trace-the-network-layers).
Do not open additional ports.

### Isolate network failures

These exercises are manual. Keep the healthy Ingress, Service, pods and
system components unchanged. Run the successful checks first.

**Wrong selector and missing endpoints.** Check for an unused Service
name and an unused selector. Stop if either query returns objects.

```sh
workload get service network-fault --ignore-not-found -o name
workload get pods -l exercise=missing-network-backend -o name
```

Create only a disposable ClusterIP Service. Its initial selector matches
nothing. Its numeric target 81 is deliberately wrong for the next test.

```sh
workload create service clusterip network-fault --tcp=80:81 --dry-run=client -o json |
  jq '.metadata.labels={exercise:"network-fault"} | .spec.selector={exercise:"missing-network-backend"}' |
  workload create -f -
fault_endpoints() {
  workload get endpointslices -l kubernetes.io/service-name=network-fault -o json |
    jq '.items[] | {ports:.ports,endpoints:[.endpoints[]? | {addresses,conditions}]}'
}
workload describe service network-fault
fault_endpoints
```

Expect no ready backend. An empty list suggests the selector matches no
pods. For addresses with `ready:false`, inspect `workload describe pods -l "$selector"`
for probe events and termination. A Service DNS record can exist in both cases.

**Wrong target port.** Only after your disposable Service was created,
copy the healthy selector into that Service. Wait for addresses to appear.

```sh
fault_patch=$(workload get service nginx -o json |
  jq -ce '[{op:"replace",path:"/spec/selector",value:.spec.selector}]')
workload patch service network-fault --type=json -p="${fault_patch:?}"
fault_endpoints
net_http http://network-fault/
```

Expect ready pod IPs on port 81 and a refused or timed-out request.
Endpoint readiness follows the pod. It cannot guarantee that an arbitrary
numeric Service target is listening. Compare the working Service's named
target with the container port. Delete this temporary Service during cleanup.

**DNS failure.** Run `net_exec nslookup absent-network-test.platform-lab.svc.cluster.local.`
and expect a negative answer. Repeat the known-good absolute lookup above.
If both fail but the ClusterIP works, inspect the resolver search list,
kube-dns endpoints and [CoreDNS](../runbooks/k3d.md#dns-forwarding-warning). Correct the
client name or namespace. Do not edit the DNS deployment.

**Host mismatch or unreachable ingress.** Compare the four loopback requests
above. A Traefik 404 for a wrong Host should recover with the correct
header. For an unreachable example, stop the 18080 port-forward, verify
`lsof -nP -iTCP:18080 -sTCP:LISTEN` prints nothing and repeat
`local_http http://127.0.0.1:18080/`. Expect connection refusal. Restart
the forward to recover. This isolates a missing listener without touching
8080. For a real 8080 failure use the following checks.

| Symptom | Check and recover |
| --- | --- |
| Connection refused or timeout | Check [Docker publications and Mac listeners](../runbooks/k3d.md#verify-readiness-and-ingress). Use 127.0.0.1:8080. If forwarding is absent, stop the exercise and investigate the platform. |
| Correct host still returns 404 | Inspect `workload describe ingress nginx` and `lab_api get ingressclass traefik`. Verify the web entry point, path and Host. Review `workload diff -k "$lesson"` before restoring lab drift. |
| 503 or 502/504 | Inspect `nginx_endpoints`, pod readiness and the Service port chain. Empty backends can yield 503. Refused or stalled upstream connections can yield 502/504. Compare direct IP and Service tests before blaming DNS. |

### Remove network diagnostics

Check ownership first. Skip each deletion unless you successfully created
that exact object and its `exercise` label still matches its name.

```sh
workload get service/network-fault pod/network-client --ignore-not-found --show-labels
```

```sh
workload delete service/network-fault --ignore-not-found
workload delete pod/network-client --ignore-not-found --timeout=90s
workload get service/network-fault pod/network-client --ignore-not-found -o name
workload describe resourcequota lab-budget
nginx_endpoints
```

Expect no diagnostic objects and, after quota reconciliation, two lab
pods and two ready endpoints. Repeat the matching loopback request.

**Optional route-only rollback.** To continue with internal networking
only, confirm `workload get ingress nginx --show-labels` identifies this
lesson before removing just its route.

```sh
workload delete ingress/nginx
workload get service/nginx deployment/nginx
local_http -H 'Host: nginx.lab.test' http://127.0.0.1:8080/
```

Expect the ClusterIP and two replicas to remain. Once Traefik reconciles,
the host should return 404. A later `restore_workload` reinstates the route.
For a complete teardown use [full cleanup](#clean-up-safely).

## A. Scale out and back

```sh
workload scale deployment/nginx --current-replicas=2 --replicas=3
workload rollout status deployment/nginx --timeout=180s
workload get replicasets,pods -l "$selector" -o wide
nginx_endpoints
workload scale deployment/nginx --current-replicas=3 --replicas=2
restore_workload
nginx_endpoints
```

The Deployment controller scales the same ReplicaSet. Expect three Ready
pods and three ready endpoints, then two. Allow time for terminating pods
to disappear. A failed count guard means the starting state differs.
Inspect replicas and events before restoring. Scaling alone creates no
pod-template revision.

## B. Replace one test pod

Start at two healthy replicas. Review both names and owner references.
Select one non-terminating pod owned by an Nginx ReplicaSet.

```sh
workload get pods -l "$selector" -o custom-columns='POD:.metadata.name,OWNER:.metadata.ownerReferences[0].name,UID:.metadata.uid'
victim=$(workload get pods -l "$selector" -o json |
  jq -er '[.items[] | select(.metadata.deletionTimestamp==null and
    any(.metadata.ownerReferences[]?; .controller and .kind=="ReplicaSet" and (.name|startswith("nginx-"))))
    | .metadata.name][0] // empty')
echo "$victim"
```

Only after confirming the selected name, delete that single test pod.

```sh
workload delete pod "${victim:?No matching lab pod}" --timeout=60s
workload get pods -l "$selector" -o wide --watch
```

The ReplicaSet detects a shortfall. Look for a new name and UID, possibly
on another node. Replacement may finish before the watch starts. Stop
with Ctrl-C when two pods are Ready, repeat the owner query and run
`restore_workload`. If no replacement appears, inspect the active ReplicaSet
and scheduling events. The original pod identity is gone permanently.

## C. Roll out a second pinned image

```sh
prior_revision=$(workload get deployment/nginx -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}')
next_image='docker.io/library/nginx:1.31.11-alpine@sha256:25a0ee122bb000ec1286aa01f6dd34c8e01fb1a2c730e723398c513093cdc2c8'
workload set image deployment/nginx nginx="$next_image"
workload get replicasets,pods -l "$selector" -o wide
workload rollout status deployment/nginx --timeout=180s
workload rollout history deployment/nginx
```

The template change creates a revision. The controller progressively
moves replicas to the new ReplicaSet as readiness succeeds. Expect the
new image on both pods. If progress stalls, check image pulls, capacity
for the surge pod and probe events. Proceed to D even after a failed update.

## D. Roll back the Deployment

```sh
workload rollout undo deployment/nginx --to-revision="${prior_revision:?Run C first}"
workload rollout status deployment/nginx --timeout=180s
workload get deployment/nginx -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
workload rollout history deployment/nginx
restore_workload
workload diff -k "$lesson"
```

Expect the stable image and two Ready replicas. The Deployment controller
reuses the earlier template under a new revision number. Rollback affects
the pod template only. If revision history is missing, restore directly
from Git with `restore_workload` and check the diff.

## E. Break readiness on a surge pod

Start with a healthy, unchanged two-replica Deployment. Change only the
test template's readiness URL. The default Nginx site returns 404 there.

```sh
workload patch deployment/nginx --type=json -p='[{"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/path","value":"/missing-ready"}]'
workload get pods -l "$selector" -o wide --watch
```

Wait for the new pod to remain Running but 0/1 Ready. Stop the watch
with Ctrl-C. Inspect the failure, then restore immediately.

```sh
workload events --types=Warning
nginx_endpoints
restore_workload
workload get pods -l "$selector"
nginx_endpoints
workload diff -k "$lesson"
```

The kubelet reports failed readiness without restarting the container.
The new endpoint should be unready while both original pods serve.
The rollout stalls because zero unavailable replicas are allowed.
Restoring the template removes the bad revision's pod and returns to
two ready endpoints. If you see restarts or no surge pod, inspect
startup, liveness and scheduling events. Do not wait for the broken
rollout to complete before restoring.

## F. Trigger liveness on an isolated pod

Use a standalone copy with a distinct label so neither the Service nor
the ReplicaSet selects it. Only its liveness path changes. Check that
`nginx-liveness` is unused. Stop if the first query prints a name.

```sh
workload get pod nginx-liveness --ignore-not-found -o name
```

```sh
workload get deployment/nginx -o json |
  jq '{apiVersion:"v1",kind:"Pod",metadata:{name:"nginx-liveness",
       labels:{"exercise":"nginx-liveness"}},spec:.spec.template.spec}
      | .spec.containers[0].livenessProbe.httpGet.path="/missing-live"' |
  workload create -f -
workload get pod nginx-liveness --watch
```

After startup passes, expect three consecutive HTTP failures over roughly
30 seconds, then a higher RESTARTS count with the same pod UID. The
kubelet restarts the container. Stop the watch with Ctrl-C after one
restart. If it never restarts, check startup success and probe events.
Only after a successful create in this step, inspect and remove this copy.

```sh
workload events --for pod/nginx-liveness
workload logs nginx-liveness --previous --tail=10
workload delete pod nginx-liveness --timeout=60s
restore_workload
```

Expect `Unhealthy` and `Killing` events. Previous logs require a completed
restart. Remove the test pod even if logs are unavailable. No controller
recreates it.

## G. Compare usage, requests and limits

```sh
workload get deployment/nginx -o json | jq '.spec.template.spec.containers[0].resources'
workload top pods -l "$selector" --containers
workload top pods -l "$selector" --sum
```

With two replicas, requests total 100m CPU and 64 MiB. Combined limits
are 400m CPU and 128 MiB, enforced per container. 1000m equals one core.
Compare each sample with its request and limit separately. Low idle usage
is normal. A request guides placement and a limit bounds use. If metrics
are missing after startup, allow several scrape intervals and follow
[metrics diagnostics](../runbooks/k3d.md#inspect-node-resources-and-metrics).
This exercise changes nothing. Return to two replicas before comparing measurements.

## Namespace governance

Run [target selection](#select-the-target) and [manual deployment](#deploy-manually)
first. If the namespace is missing, stop until you intend to create it.
Use the same terminal for the functions below. Work through one experiment
at a time, starting with only two Ready Nginx pods and no active rollout.

### Inspect the budget

```sh
workload get resourcequota,limitrange
workload describe limitrange container-defaults
workload describe resourcequota lab-budget
workload get pods -o wide
workload top pods --containers
```

[LimitRange](../../environments/local/platform-lab/limitrange.yaml)
supplies missing per-container requests and limits when pods enter the API.
Nginx already declares the same values. Existing pods retain their settings.
[ResourceQuota](../../environments/local/platform-lab/resourcequota.yaml)
counts admitted non-terminal pods across the **entire namespace**, including
Pending pods. The labels on the policy objects do not restrict their scope.

| Quota key | Two pods | Three with surge | Six pods | Hard |
| --- | ---: | ---: | ---: | ---: |
| `requests.cpu` | 100m | 150m | 300m | 500m |
| `limits.cpu` | 400m | 600m | 1200m | 2 cores |
| `requests.memory` | 64Mi | 96Mi | 192Mi | 512Mi |
| `limits.memory` | 128Mi | 192Mi | 384Mi | 1Gi |
| `pods` | 2 | 3 | 6 | 6 |

Compare Used with Hard after status settles. Quota checks declared
quantities at admission. It reserves no physical CPU or RAM, and there
is no aggregate runtime throttle at the namespace boundary. The scheduler
checks requests against individual nodes. The kernel enforces container
limits. Compare actual measurements with [exercise G](#g-compare-usage-requests-and-limits).
At six pods, a rollout needing a seventh surge pod can stall with
`maxUnavailable: 0`. Restore two before making any template change.

### Observe default allocation

Derive a single standalone pod from the current Nginx template. Its
distinct label keeps it outside the Service and ReplicaSet. Reuse this
function for placement trials. It only emits JSON.

```sh
trial_pod() {
  workload get deployment/nginx -o json |
    jq '{apiVersion:"v1",kind:"Pod",metadata:{name:"nginx-placement",
         labels:{exercise:"nginx-placement"}},spec:.spec.template.spec}'
}
workload get pod nginx-placement --ignore-not-found -o name
trial_pod | jq 'del(.spec.containers[0].resources)' |
  workload create --dry-run=server --validate=strict -f - -o json |
  jq '.spec.containers[0].resources'
workload describe resourcequota lab-budget
```

Stop if the trial name is occupied. Only the streamed copy omits resources.
Expect admission to inject 50m/32Mi requests and 200m/64Mi limits.
The dry run leaves Used unchanged and creates no pod. Missing defaults or
a quota complaint about required resources warrants checking the namespace
and active LimitRange. Allow time for new policies to reach admission.

### Scale within quota and exceed it

Run only when Nginx is the sole pod workload. A running storage demo
uses a slot. [Stop it safely](storage-basics.md#stop-and-resume-without-deleting-storage)
before testing the six-pod ceiling. Check the Deployment, ReplicaSet and actual
quota status. Stop unless all six are Ready and Used shows six pods.

```sh
workload scale deployment/nginx --current-replicas=2 --replicas=6
workload rollout status deployment/nginx --timeout=180s
workload get deployment,replicaset,pod -l "$selector"
workload describe resourcequota lab-budget
```

**Manual rejection exercise.** Request seven only after checking that
`lab-budget` is active. The Deployment scale request can succeed because
the quota applies when its ReplicaSet tries to create the seventh pod.

```sh
workload scale deployment/nginx --current-replicas=6 --replicas=7
workload get deployment,replicaset,pod -l "$selector"
workload describe replicasets -l "$selector"
workload events --types=Warning
```

Look for six existing pods, a desired count of seven and a ReplicaSet
`FailedCreate` event containing `exceeded quota`. Allow a controller retry
if the event is delayed. No seventh pod exists to describe. If fewer than
six appear, check other consumers and the reported quota key. If seven
appear, inspect the policy and context. Recover immediately in either case.

```sh
restore_workload
workload get pods -o wide
workload describe resourcequota lab-budget
workload diff -k "$lesson"
```

Wait for terminating pods to disappear and Used to return to the two-pod
column. Expect a clean diff. The ReplicaSet stops retrying because the
desired count is satisfied.

## Scheduling lab

Use the [target helpers](#select-the-target), a healthy two-replica
Deployment and the [trial_pod function](#observe-default-allocation).
Start with a free slot and an unused trial name. Each trial creates a
single independent Nginx pod. Deleting it restores the original workload
without patching the Deployment. No additional node labels are needed.

```sh
lab_api get nodes --show-labels
lab_api get nodes -o custom-columns='NODE:.metadata.name,HOST:.metadata.labels.kubernetes\.io/hostname,TAINTS:.spec.taints,CORDONED:.spec.unschedulable'
workload get pods -o wide
workload describe resourcequota lab-budget
host_a=k3d-project2027-agent-0
host_b=k3d-project2027-agent-1
observe_trial() {
  workload get pod nginx-placement -o wide
  workload events --for pod/nginx-placement
}
run_trial() {
  workload create -f - &&
    workload wait --for=condition=Ready pod/nginx-placement --timeout=120s &&
    observe_trial
}
remove_trial() {
  workload get pod nginx-placement -o json |
    jq -e '.metadata.labels.exercise=="nginx-placement" and (.metadata.ownerReferences==null)' >/dev/null &&
    workload delete pod nginx-placement --timeout=90s
}
```

Verify both hostname **label values** match the variables. Use the actual
values if different. Leave the server and existing labels unchanged.
For a positive case, `run_trial` reads the pod from the pipeline, creates
it, waits for readiness and displays the node and events. The chained
removal runs only after success. For an unexpected timeout use
[diagnostics](#diagnose-missing-replicas) and remove your trial. Repeat
`observe_trial` if the scheduler has not yet responded. Run `remove_trial`
only for your own successful create, even if the pod stays Pending.
Wait for deletion before reusing the name. If interrupted, reselect the
target, redefine the functions and check the pod's label before removal.

### Select an exact hostname

```sh
trial_pod | jq --arg host "$host_a" '.spec.nodeSelector={"kubernetes.io/hostname":$host}' |
  run_trial && remove_trial
```

Every selector pair must match. Expect agent 0. If it cannot schedule,
check that agent's labels, taints and free requests. A selector does not
override another filter.

### Require one of two hosts

```sh
trial_pod | jq --arg a "$host_a" --arg b "$host_b" '
  .spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution={
    nodeSelectorTerms:[{matchExpressions:[{key:"kubernetes.io/hostname",operator:"In",values:[$a,$b]}]}]}' |
  run_trial && remove_trial
```

Required affinity filters out the server. Either agent may win. Multiple
expressions within a term are ANDed, separate terms are ORed. A later
label change alone does not evict the running pod. Check both eligible
agents if scheduling fails.

### Prefer a host

```sh
trial_pod | jq --arg host "$host_b" '
  .spec.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution=[
    {weight:100,preference:{matchExpressions:[{key:"kubernetes.io/hostname",operator:"In",values:[$host]}]}}]' |
  run_trial && remove_trial
```

Agent 1 receives a scoring preference after hard filters. Other scoring
rules and available capacity can outweigh it. A different host is valid.
If Pending, inspect hard constraints first.

### Avoid other Nginx pods

```sh
workload get pods -l "$selector" -o wide
trial_pod | jq '
  .spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution=[
    {labelSelector:{matchLabels:{"app.kubernetes.io/instance":"workload-basics"}},
     topologyKey:"kubernetes.io/hostname"}]' |
  run_trial && remove_trial
```

Compare the three placements. The trial must avoid hosts with matching
pods in this namespace. It can land on the schedulable server. If all
eligible hosts already contain a match, this hard rule leaves it Pending.
Check the actual matching pods and hostname labels before removing it.

### Diagnose missing replicas

**Manual Pending exercise.** Verify the invented hostname returns no nodes,
then create a trial with an impossible selector. Keep its quota slot free
before starting.

```sh
lab_api get nodes -l kubernetes.io/hostname=absent-workload-lab
trial_pod | jq '.spec.nodeSelector={"kubernetes.io/hostname":"absent-workload-lab"}' |
  workload create -f -
observe_trial
workload get pods --field-selector=status.phase=Pending -o wide
workload describe pod nginx-placement
workload describe deployment nginx
workload get events --sort-by=.metadata.creationTimestamp
workload describe resourcequota lab-budget
```

| Observation | Investigation |
| --- | --- |
| ReplicaSet `FailedCreate`, exceeded quota, missing pod | Admission refused creation. Inspect [Used and Hard](#inspect-the-budget) and ReplicaSet events. Restore the declared count. |
| Pod exists, no node, `PodScheduled=False`, `FailedScheduling` | Admission succeeded and Used includes the pod. Compare scheduler messages with labels, affinity, untolerated taints and remaining requests. |
| Pending with a node assigned | Binding succeeded. Check image pulls, sandbox creation and container events. |

Expect the second case with a selector mismatch and three charged pods.
Delete the unschedulable trial. Keep the nodes intact.

```sh
remove_trial
workload get pods -o wide
workload describe resourcequota lab-budget
```

Expect the original two replicas and restored budget. For a stuck
Deployment from the quota exercise use `restore_workload` separately.

### Check capacity before a taint

**Optional, manual, cluster-wide effect.** Repeat this preflight immediately
before the exercise. A prior snapshot cannot authorise a change.
No other experiments or rollouts should be running. Define
[platform_sample](#measure-the-platform-before-and-after) first.

```sh
make status
lab_api get pods -A -o wide
lab_api get nodes -o json | jq -c '.items[] | {
  node:.metadata.name,taints:(.spec.taints // []),cordoned:(.spec.unschedulable // false),
  allocatable:.status.allocatable,conditions:[.status.conditions[] | [.type,.status]]}'
lab_api describe nodes | sed -n '/^Name:/p; /^Allocated resources:/,/^Events:/p'
lab_api get deploy,sts,ds -A -o json | jq -c '.items[] | .spec.template.spec as $p |
  {name:.metadata.name,namespace:.metadata.namespace,selector:$p.nodeSelector,affinity:$p.affinity,
   requests:[$p.containers[].resources.requests],tolerations:$p.tolerations,
   spread:$p.topologySpreadConstraints,hostPorts:[$p.containers[].ports[]?.hostPort // empty]}'
lab_api get pvc -A
workload describe resourcequota lab-budget
platform_sample
```

Proceed only if all checks pass and you have permission to temporarily
change agent 0. Otherwise skip the exercise.

- Require three Ready, schedulable nodes, no pressure or existing taints,
  healthy platform controllers, the two lab replicas, no Pending pods
  and no conflicting trial. Check quota room for the extra pod.
- Subtract current requests from allocatable per node. Confirm room for
  50m, 32Mi and one pod on the target, and for replacement replicas of
  existing workloads on eligible hosts. Review host ports, volume locality,
  selectors and hard affinity. Stop if any capacity or dependency is unclear.
- Compare actual VM headroom and usage too. Several system containers
  declare no requests. On 29 December the pods on each agent requested
  100m and 70Mi before Nginx. ServiceLB needed ports 80 and 443 on every
  node and lacked a toleration for a custom hard taint. Use only the
  soft preference below to keep all three nodes eligible for replacements.

### Try a temporary soft taint and toleration

Keep the removal command ready in a second terminal with the target helpers.
After preflight, add a new key without overwriting any existing taint.
If the add fails, stop and leave existing keys alone.

```sh
lab_api taint node k3d-project2027-agent-0 lab.project2027.local/placement=trial:PreferNoSchedule
lab_api get node k3d-project2027-agent-0 -o jsonpath='{.spec.taints}{"\n"}'
```

Run one ordinary copy and one with a matching toleration, sequentially.
Remove the taint immediately on any unexpected result.

```sh
trial_pod | run_trial && remove_trial
trial_pod | jq '.spec.tolerations += [{key:"lab.project2027.local/placement",operator:"Equal",
  value:"trial",effect:"PreferNoSchedule"}]' | run_trial && remove_trial
```

The scheduler tries to avoid agent 0 for the first pod. The matching
toleration removes that penalty for the second. It never forces placement.
Both pods can land on the same node. Existing pods stay in place.

**Rollback, including after interruption.** Confirm the key, value and
effect still match your change, then remove only that key and effect.
Remove any leftover owned trial with `remove_trial`.

```sh
lab_api get node k3d-project2027-agent-0 -o jsonpath='{.spec.taints}{"\n"}'
lab_api taint node k3d-project2027-agent-0 lab.project2027.local/placement:PreferNoSchedule-
lab_api get node k3d-project2027-agent-0 -o json | jq -e '(.spec.taints // []) == []'
make status
workload diff -k "$lesson"
```

Expect no taints, healthy platform components and no workload drift.
The [production design notes](../architecture/kubernetes-cluster.md#placement-and-budgets-beyond-the-lab)
explain where permanent labels and scheduling policies would belong.

## Clean up safely

Stop here if Argo CD owns Nginx or the namespace policies. Never delete
the namespace under a registered Application.

Stop port forwarding and watches. Finish [network cleanup](#remove-network-diagnostics).
Check names, ownership and labels
first. If F was interrupted, confirm the isolated pod belongs to that
exercise and finish its removal. Complete [taint rollback](#try-a-temporary-soft-taint-and-toleration)
if applicable and remove your placement trial first. Leave unrelated resources untouched.

```sh
lab_api get namespace platform-lab --show-labels
workload get deployment/nginx service/nginx ingress/nginx --ignore-not-found --show-labels
workload get replicasets,pods --show-labels
```

Only after confirming the three named Nginx resources belong to the exercise,
remove the route, Service and Deployment. Kubernetes garbage-collects the owned
ReplicaSets and pods. This leaves the namespace intact.

```sh
workload delete ingress/nginx service/nginx deployment/nginx --ignore-not-found --cascade=foreground --timeout=120s
workload get ingress,deployment,replicaset,pod,service -l "$selector"
```

Expect no matching resources. If the storage lab still uses these policies,
keep them. To undo governance separately, verify the
policy labels and ownership first. Removing the policies affects all new
pods here. It leaves admitted pods unchanged. Only remove policies created
for this exercise. `restore_workload` restores only Nginx. To restore
the policies use [namespace preparation](../runbooks/argocd.md#prepare-namespace-governance).

```sh
workload get resourcequota,limitrange --show-labels
```

After the ownership check, remove only the two named policies.

```sh
workload delete resourcequota/lab-budget limitrange/container-defaults
workload get resourcequota,limitrange
```

Expect no lab policies. For a **full reset**, only if you created
this namespace for the lesson, inventory all listable resource types first.
**Stop if any PVC or StatefulSet remains.** Namespace deletion also
deletes retained claims and can trigger permanent data loss.

```sh
lab_api api-resources --verbs=list --namespaced -o name |
  while read -r kind; do workload get "$kind" -o name || break; done
```

Expect only namespace defaults such as the default service account,
root CA ConfigMap and possibly retained events. Stop on any errors,
unknown resources or uncertain ownership. **Deleting a namespace removes
everything inside it.** After explicit review and approval only, run

```sh
remaining=$(workload get pvc,statefulset -o name) && [[ -z "$remaining" ]] &&
  lab_api delete namespace platform-lab --timeout=120s
lab_api get namespace platform-lab --ignore-not-found -o name
make status
```

Expect no namespace and a healthy platform. If deletion stalls, inspect
`lab_api describe namespace platform-lab` and investigate remaining objects.
Do not force finalizers. Repeat the platform measurement. To rebuild, start with target selection
and the manual deployment procedure.
