# Workload basics on project2027

This optional exercise uses one disposable namespace on the dedicated
cluster. It has no persistent data, public endpoint or GitOps controller.
Run one block at a time from the checkout root in macOS zsh. Stop at any
unexpected result. Sections A–H are manual. Run A–F separately, except
that C leads directly into D. Take the first H sample **before** deployment.

## Select the target

Use the [tested tools and running lab](infrastructure-setup.md#4-verify-and-recover).
The functions below always select the private client file and context.
`workload` also fixes the namespace. Repeat this block in any new terminal.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
lesson=tests/kubernetes/workload-basics
selector='app.kubernetes.io/name=nginx,app.kubernetes.io/instance=workload-basics'
lab_api() { kubectl --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 "$@"; }
workload() { lab_api --namespace=platform-lab "$@"; }
make status
lab_api get namespace platform-lab --ignore-not-found --show-labels
```

Require engine `colima-project2027`, API `https://127.0.0.1:6445` and three
Ready nodes. First use expects no matching namespace. Stop if it exists
unless you can confirm it is your own retained exercise. Never adopt a
shared namespace. For targeting errors use [client checks](k3d.md#missing-kubernetes-context).

## What the manifests teach

Follow the [controller sequence](../architecture/kubernetes-cluster.md#control-plane-and-workers)
while reading the [Kustomize inputs](../../tests/kubernetes/workload-basics/).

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
  controller tracks matching pod addresses and readiness. No ingress or
  node port is required.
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
yamllint "$lesson"
lab_api kustomize "$lesson"
workload apply --dry-run=client --validate=strict -k "$lesson" -o name
```

Expect a Namespace, a Service and a Deployment. Test their wiring
with the rendered objects. Expect `true`. If it fails, compare the
selectors, pod labels and named ports in the render before proceeding.

```sh
workload create --dry-run=client -k "$lesson" -o json |
  jq -se 'map({key:.kind,value:.}) | from_entries |
    .Deployment.spec as $d | .Service.spec as $s |
    $d.template.spec.containers[0] as $c |
    $s.selector == $d.selector.matchLabels and
    $s.selector == $d.template.metadata.labels and ($s.selector | length) > 0 and
    $s.ports[0].targetPort == $c.ports[0].name and
    ([$c.startupProbe,$c.readinessProbe,$c.livenessProbe] |
      all(.httpGet.port == $c.ports[0].name and .httpGet.path == "/"))'
```

On a **fresh cluster**, a [server dry run](https://kubernetes.io/docs/reference/using-api/api-concepts/#dry-run)
does not save the Namespace. Later requests to it would return
`NotFound`. For admission checks only, substitute the existing `default`
namespace in the stream. This keeps the Namespace object itself unchanged.
Keep `--dry-run=server` on the receiving command. Never deploy this stream.

```sh
lab_api kustomize "$lesson" |
  sed 's/^  namespace: platform-lab$/  namespace: default/' |
  lab_api --namespace=default create --dry-run=server --validate=strict -f -
lab_api get namespace platform-lab --ignore-not-found -o name
```

Expect three server dry-run results and no new namespace. If names collide,
leave the existing resources alone. The final namespace has its own
admission policies, so repeat validation there once it exists.

**Validation scope.** The render, strict client check and substituted
server dry run passed on project2027. Both healthy pod templates also
passed server dry runs in `default`. Image indexes and account settings
were checked upstream. Pulls, startup, HTTP behaviour, exercises and
cleanup still require a manual run.

## H. Measure the platform before and after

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
[VM CPU measurement](k3d.md#inspect-node-resources-and-metrics) each time.
Metrics Server samples kubelets. Cache warming and normal variation can
hide a small idle workload. If samples are absent or stale, check the
Metrics API there. Compare with the [shared VM baseline](../architecture/kubernetes-cluster.md#initial-health-baseline).
Avoid summing overlapping layers. Sampling is read-only. Cleanup restores
the workload-free comparison point.

## Deploy manually

For first use only, create the Namespace separately. `create` refuses
an existing name. Stop on failure. For your own retained lab skip only
this first command.

```sh
lab_api create --save-config -f "$lesson/namespace.yaml"
```

Run the exact dry run first. On success, apply the rendered objects and
wait for two available replicas.

```sh
workload apply --dry-run=server --validate=strict -k "$lesson"
```

```sh
restore_workload() {
  workload apply -k "$lesson" &&
    workload rollout status deployment/nginx --timeout=180s
}
restore_workload
```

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
Collect the second H sample set and run G now.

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
[metrics diagnostics](k3d.md#inspect-node-resources-and-metrics).
This exercise changes nothing. Return to two replicas before comparing H.

## Clean up safely

Stop port forwarding and watches. Check names, ownership and labels
first. If F was interrupted, confirm the isolated pod belongs to that
exercise and finish its removal. Leave unrelated resources untouched.

```sh
lab_api get namespace platform-lab --show-labels
workload get deployment/nginx service/nginx --show-labels
workload get replicasets,pods --show-labels
```

Only after confirming the two named resources carry the exercise labels,
remove the Service and Deployment. Kubernetes garbage-collects the owned
ReplicaSets and pods. This leaves the namespace intact.

```sh
workload delete service/nginx deployment/nginx --cascade=foreground --timeout=120s
workload get deployment,replicaset,pod,service -l "$selector"
```

Expect no matching resources. For a **full reset**, only if you created
this namespace for the lesson, inventory all listable resource types first.

```sh
lab_api api-resources --verbs=list --namespaced -o name |
  while read -r kind; do workload get "$kind" -o name || break; done
```

Expect only namespace defaults such as the default service account,
root CA ConfigMap and possibly retained events. Stop on any errors,
unknown resources or uncertain ownership. **Deleting a namespace removes
everything inside it.** After explicit review and approval only, run

```sh
lab_api delete namespace platform-lab --timeout=120s
lab_api get namespace platform-lab --ignore-not-found -o name
make status
```

Expect no namespace and a healthy platform. If deletion stalls, inspect
`lab_api describe namespace platform-lab` and investigate remaining objects.
Do not force finalizers. Repeat H. To rebuild, start with target selection
and the manual deployment procedure.
