# K3d operations and recovery

For routine operations use the [Make targets](infrastructure-automation.md#target-reference).
Use this guide for manual work, independent verification and recovery.
Read the [cluster design](../architecture/kubernetes-cluster.md) for the
network and storage model. Run commands from the checkout root in a
dedicated zsh terminal. Stop on any unexpected result.

## Verify the engine

Complete the [prerequisites and inventory](infrastructure-setup.md) and
[start the dedicated VM](colima.md#start-the-lab) if authorised. Never
run the manual create procedure after `make up`. The active Docker selection
may point elsewhere. Verify the [VM and Docker CLI](colima.md#verify-docker-connectivity)
and define these helpers once. They scope endpoint overrides to a subshell
and isolate K3d's implicit client writes. The private directory holds only
this session's generated files. Stop if `mktemp` fails.

```sh
umask 077
lab_dir=$(mktemp -d /private/tmp/project2027.XXXXXXXX)
lab_k3d() (
  set -eu
  set -o pipefail
  unset DOCKER_CONTEXT DOCKER_HOST DOCKER_TLS DOCKER_TLS_VERIFY DOCKER_CERT_PATH COLIMA_PROFILE
  socket=$(colima status --profile project2027 --json | jq -er '.docker_socket')
  endpoint=$(docker context inspect colima-project2027 --format '{{.Endpoints.docker.Host}}')
  [[ "$endpoint" == unix:///* && "$endpoint" == "$socket" && -S "${endpoint#unix://}" ]] || exit 1
  export DOCKER_HOST="$endpoint"
  [[ "$(docker info --format '{{.Name}}')" == colima-project2027 ]] || exit 1
  KUBECONFIG="${lab_dir:?}/config" k3d "$@"
)
lab_k3d cluster list
```

`DOCKER_HOST` identifies the verified daemon for K3d. A socket mismatch
or unexpected daemon name aborts the call. Expect a row for an existing
cluster, including one that is stopped. If running, verify the three
[port mappings](#verify-readiness-and-ingress) before using credentials.
If stopped, use [resume](#stop-and-restart). For an absent cluster check
for conflicting objects first.

### Check names and ports

| Command | Purpose and expected result |
| --- | --- |
| `docker --context colima-project2027 ps -a --format '{{.Names}} {{.Ports}}'` | Check for old nodes and published ports. Investigate collisions. |
| `docker --context colima-project2027 network ls --filter name=project2027` | Check for an existing bridge. Expect only headers for a new lab. |
| `docker --context colima-project2027 volume ls --filter name=project2027` | Look for retained volumes. Expect only headers for a new lab. |
| `lsof -nP -iTCP:6445 -iTCP:8080 -iTCP:8443 -sTCP:LISTEN` | Check macOS. No output and exit code 1 normally mean no matches. |
| `colima ssh --profile project2027 -- ss -lnt` | Check VM listeners. Before creation or restart, none should occupy 6445, 8080 or 8443. |

## Validate and create once

Run only for a new lab. Lint both inputs and parse the K3d schema into a
temporary file. Expect no lint errors and `k3d.io/v1alpha5#simple` from
K3d. Use the original repository file for provisioning.

```sh
yamllint infrastructure/local/colima.yaml infrastructure/local/k3d-config.yaml
lab_k3d config migrate infrastructure/local/k3d-config.yaml "${lab_dir:?}/validated.yaml"
```

After the checks pass, create the cluster. K3d pulls the pinned ARM64-capable
K3s image, starts the nodes and waits up to five minutes for initial readiness.
The inventory should show `project2027` with `1/1` servers, `2/2` agents and
a load balancer. The node list should include the server, both agents and proxy.

```sh
lab_k3d cluster create --config infrastructure/local/k3d-config.yaml
lab_k3d cluster list project2027
lab_k3d node list
```

## Missing Kubernetes context

During initial setup, K3d created the cluster, but kubectl could not find
`k3d-project2027`. A later command used the previously selected API at
`127.0.0.1:6443`. An explicit missing context fails locally. A failed
selection leaves later unqualified commands pointing to the prior cluster.

The [YAML](../../infrastructure/local/k3d-config.yaml) sets
`updateDefaultKubeconfig` and `switchCurrentContext` to false. This leaves
registration and selection as separate, deliberate steps. A context links
a cluster endpoint to a user and optionally a namespace. Client precedence
is `--kubeconfig`, then `KUBECONFIG`, then `$HOME/.kube/config`. In a macOS
colon list, earlier files win on duplicate entries. Automation requires a
single file. See [kubectl loading rules](https://kubernetes.io/docs/concepts/configuration/organize-cluster-access-kubeconfig/).

Inspect the current file selection and context names without printing any
credentials. If the lab name is missing or the server differs, verify the
engine and API publication first. If the URL matches but TLS fails, check
for a retired cluster's credentials. Never bypass API certificate checks.

```sh
printf 'Client file(s) %s\n' "${KUBECONFIG:-$HOME/.kube/config}"
kubectl config get-contexts
kubectl --context=k3d-project2027 config view --minify -o 'jsonpath={.clusters[0].cluster.server}{"\n"}'
docker --context colima-project2027 port k3d-project2027-serverlb
```

Expect `https://127.0.0.1:6445` and loopback bindings for the API and both
ingress ports. Choose one access method. In [K3d 5.9.0](https://github.com/k3d-io/k3d/blob/v5.9.0/cmd/kubeconfig/kubeconfigMerge.go)
`write` and `merge` are aliases. The output flags select the file.

### Temporary session access

After [defining the helpers](#verify-the-engine), generate an isolated
client file. This preserves the original file and selects the context only
in the temporary copy. Expect the path and `k3d-project2027`.

```sh
lab_k3d kubeconfig write project2027 --output "${lab_dir:?}/config" --kubeconfig-switch-context
export KUBECONFIG="$lab_dir/config"
kubectl config current-context
```

Follow the probes below. [End the session](#end-the-session) when finished.

### Persistent access

Use the dedicated path from [setup](infrastructure-setup.md#3-select-access-and-provision).
With the cluster running, `make kubeconfig` registers or repairs the lab
entry and `make status` verifies the chosen file. The script protects other
entries and saves a private backup before changing an existing file.

For a manual **first merge** into a new file, use the verified helper
instead. The existence check protects established credentials. Conflicts
fail with `--update=false`. A new file may select its first context.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
mkdir -p "$HOME/.kube"
[[ ! -e "$KUBECONFIG" && ! -L "$KUBECONFIG" ]] &&
  lab_k3d kubeconfig merge project2027 --output "$KUBECONFIG" \
    --update=false --kubeconfig-switch-context=false
kubectl config get-contexts
```

Expect the lab entry. `kubectl --context=k3d-project2027` selects it per
command. To change the saved selection in the chosen file deliberately,
record the previous name first, then run `kubectl config use-context k3d-project2027`.
Repeat with the prior name to undo that switch.

### Restore a private client backup

Only restore when no later edits would be lost. In the same shell, check the
active single-file destination and the backup printed by `make kubeconfig`.
The block verifies that the backup is a sibling, preserves the current
file, restores the saved contents and lists the restored contexts.
Do not paste credentials or backup contents into Git or logs.

```sh
(
  set -eu
  umask 077
  target="${KUBECONFIG:?Select the original destination file first}"
  [[ "$target" == /* && "$target" != *:* && -f "$target" && ! -L "$target" ]] || exit 1
  printf 'Restore destination %s\n' "$target"
  read -r 'saved?Absolute path to the private backup: '
  [[ "$saved" == "${target:h}"/.project2027-backup.* && -f "$saved" && ! -L "$saved" ]] || exit 1
  kubectl --kubeconfig="$saved" config get-contexts
  read -r 'confirm?Type RESTORE to replace the selected file: '
  [[ "$confirm" == RESTORE ]] || exit 1
  prior=$(mktemp "$target.before-restore.XXXXXXXX")
  cat "$target" > "$prior"
  chmod 600 "$target"
  cat "$saved" > "$target"
  kubectl --kubeconfig="$target" config get-contexts
)
```

## Verify readiness and ingress

Use either the dedicated export from setup or the temporary file above.
Confirm the [engine and API address](#missing-kubernetes-context) first.
Define this read-only shortcut in the same terminal.

```sh
lab_kubectl() {
  kubectl --kubeconfig="${KUBECONFIG:?Select one lab file}" --context=k3d-project2027 "$@"
}
```

Liveness asks whether the API process is healthy. Readiness asks whether
it can serve requests. Expect `ok` from both. If readiness fails, run
`lab_kubectl get --raw='/readyz?verbose'` and investigate the failed check
before changing credentials. Wait for each named node after startup.
A missing name needs an inventory check, even when other nodes are Ready.

```sh
lab_kubectl get --raw=/livez
lab_kubectl get --raw=/readyz
lab_kubectl get nodes -o wide
lab_kubectl wait --for=condition=Ready --timeout=300s \
  node/k3d-project2027-server-0 node/k3d-project2027-agent-0 node/k3d-project2027-agent-1
```

| Command | Purpose and expected result |
| --- | --- |
| `lab_kubectl get pods -A -o wide` | Inspect scheduling across namespaces. Look for running or completed pods and investigate repeated failures. |
| `lab_kubectl get services -A` | List Services. Expect the Kubernetes API Service, cluster DNS and Traefik. |
| `lab_kubectl -n kube-system get deployments,daemonsets` | Compare ready and desired replicas. Expect them to converge, including Traefik's ServiceLB daemon set. |
| `lab_kubectl -n kube-system rollout status deployment/traefik --timeout=300s` | Confirm Traefik has finished rolling out. If still installing, wait for the deployment to appear first. |
| `lab_kubectl -n kube-system get service traefik` | Check the LoadBalancer Service exposes ports 80 and 443. |
| `lab_kubectl get storageclass,pv` | Confirm `local-path` is available as the default class. Use `lab_kubectl get pvc -A` to pair claims with volumes. A pending claim can be waiting for its first consumer. |
| `docker --context colima-project2027 port k3d-project2027-serverlb` | Expect 6443, 80 and 443 published on 127.0.0.1 at 6445, 8080 and 8443 respectively. |
| `lsof -nP -iTCP:6445 -iTCP:8080 -iTCP:8443 -sTCP:LISTEN` | Verify macOS forwarding on loopback. Investigate wildcard or non-loopback listeners before using the lab. |
| `curl --noproxy "*" -sS -o /dev/null -w "%{http_code}\n" --max-time 10 http://127.0.0.1:8080/` | Exercise the HTTP path. An unmatched route typically returns 404. |
| `curl --noproxy "*" -ksS -o /dev/null -w "%{http_code}\n" --max-time 10 https://127.0.0.1:8443/` | Exercise the local TLS path. A 404 is also normal here. Use `-k` only for this unauthenticated probe of Traefik's default certificate. |

### Inspect Docker containers and networking

The first command lists lab containers and port bindings. Expect one server,
two agents and a proxy. A tools container may also appear. The second checks
that the cluster bridge exists. The third maps container names to bridge
addresses. Expect `bridge` and the running node and proxy containers.

```sh
docker --context colima-project2027 ps -a --filter name=k3d-project2027 --format '{{.Names}} {{.Status}} {{.Ports}}'
docker --context colima-project2027 network ls --filter name=k3d-project2027
docker --context colima-project2027 network inspect k3d-project2027 --format '{{.Driver}} {{json .IPAM.Config}} {{range .Containers}}{{.Name}} {{.IPv4Address}} {{end}}'
```

## Investigate the control plane and network

Use the [read-only helper](#verify-readiness-and-ingress) and compare
with the [component inventory](../architecture/kubernetes-cluster.md#control-plane-and-workers).
Run these from macOS at the checkout root, which provides the
[shared helpers](../../scripts/lab-shell.sh). Keep raw logs, node annotations, Docker environment
and datastore contents private. The following filter displays component
names only. Missing historical log entries can mean logs rotated.

```sh
source scripts/lab-shell.sh
server=k3d-project2027-server-0
lab_docker logs "$server" 2>&1 |
  grep -Eio 'Running (kube-apiserver|kube-scheduler|kube-controller-manager|kubelet|kube-proxy)|Starting flannel|iptables Proxier|Kine available|sqlite3' |
  sort -u
lab_docker exec "$server" sh -c 'test -s /var/lib/rancher/k3s/server/db/state.db && echo "SQLite file present"'
lab_docker exec "$server" sh -c 'ls -l /proc/[0-9]*/fd/* 2>/dev/null | grep -c "/server/db/state.db$"'
```

Look for the server components, Kine and SQLite. A nonempty file and
positive count of open handles corroborate use of that database. A file
alone could be stale. Never copy a running database as a recovery test.

```sh
for node in k3d-project2027-server-0 k3d-project2027-agent-{0,1}; do
  echo "$node"
  lab_docker top "$node" -eo pid,comm | awk '$2 ~ /^(k3s|containerd)$/ {print $2}'
  lab_docker exec "$node" sh -c 'netstat -lnt | grep -E ":(6443|10250|10256|10257|10259) "'
  lab_docker exec "$node" sh -c 'test -S /run/k3s/containerd/containerd.sock && echo "CRI socket present"'
  lab_docker exec "$node" sh -c 'grep "^FLANNEL_" /run/flannel/subnet.env; ip route | grep -E "cni0|flannel[.]1"'
  lab_docker exec "$node" sh -c 'ip -d link show flannel.1 | grep -oE "vxlan id [0-9]+|dstport [0-9]+"'
  lab_docker exec "$node" sh -c 'iptables -t nat -S KUBE-SERVICES | grep "kube-system/traefik:web "'
  lab_docker logs "$node" 2>&1 | grep -Eo -- '--(cluster-cidr|proxy-mode)=[a-z0-9./]+' | sort -u
done
```

Expect K3s, containerd, the runtime socket, kubelet (10250) and kube-proxy
health (10256) on each node. Only the server should also show the API
(6443), controller manager (10257) and scheduler (10259). Check local
`cni0`, two remote Flannel routes and a common overlay CIDR, MTU, VNI
and UDP port. Compare proxy mode with the installed Traefik iptables
rules. Expect ClusterIP and load-balancer entries on each node.
For sandbox failures check `lab_docker exec "$server" sh -c 'test -s /run/flannel/subnet.env'`
on the affected node, substituting its name. Success is silent. A missing
file and recurring sandbox failures point to network initialisation.

| Read-only query | How to interpret it |
| --- | --- |
| `lab_kubectl -n kube-system get addons.k3s.cattle.io,helmcharts.helm.cattle.io,helmchartconfigs.helm.cattle.io -o name` and `lab_kubectl -n kube-system get jobs` | Inventory packages and overrides without printing values. Expect three completed installation Jobs. Investigate failed Jobs if a controller is absent. |
| `lab_kubectl -n kube-system get pods -o custom-columns='NAME:.metadata.name,IMAGES:.status.containerStatuses[*].image'` | Compare running images with the inventory. Helm chart metadata can differ from the selected image. |
| `lab_kubectl get servicecidrs` and `lab_kubectl get endpointslices -A -o custom-columns='SLICE:.metadata.name,ADDRESS:.endpoints[*].addresses,READY:.endpoints[*].conditions.ready,PORTS:.ports[*].port'` | Identify the Service range and trace each Service to ready backends. Missing endpoints suggest a selector, readiness or registration problem. |
| `lab_kubectl get ingressclass` and `lab_kubectl get ingress,gateways.gateway.networking.k8s.io,httproutes.gateway.networking.k8s.io,ingressroutes.traefik.io -A` | Expect the Traefik class and no user routes on the empty lab. Investigate endpoints and routing rules if a configured route returns 404. |
| [Inspect local storage](../labs/storage-basics.md#inspect-the-storage-stack) | Identify the configured base path, selected node, Docker volume and remaining VM space before diagnosing failed binds. |

### Trace the network layers

Start with [listener and Docker checks](#verify-readiness-and-ingress)
and the helpers in [control-plane inspection](#investigate-the-control-plane-and-network).
Compare the observed IPs, ports and versions with the [traffic diagram](../architecture/kubernetes-cluster.md#trace-a-request).

```sh
lab_docker exec k3d-project2027-serverlb nginx -v
lab_docker exec k3d-project2027-serverlb nginx -T 2>&1 |
  grep -E 'upstream |listen |proxy_pass |server k3d-'
lab_kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}' |
  grep -E '(^[.]:|kubernetes |forward [.] /etc/|cache |hosts |import )'
lab_kubectl -n kube-system get deployment traefik -o json |
  jq '.spec.template.spec.containers[] | {image,args:[.args[] | select(test("^--(providers.kubernetesingress|entrypoints.(web|websecure).address)";"i"))]}'
lab_kubectl -n kube-system get service traefik -o json |
  jq '{vip:.spec.clusterIP,ports:.spec.ports,external:.status.loadBalancer.ingress}'
lab_kubectl -n kube-system get ds -l svccontroller.k3s.cattle.io/svcname=traefik -o json |
  jq '.items[] | .status.numberReady, (.spec.template.spec.containers[] |
    {image,ports,targets:[.env[] | select(.name=="DEST_IPS" or .name=="DEST_PORT")]})'
lab_docker exec "$server" iptables -t nat -S KUBE-NODEPORTS | grep 'kube-system/traefik'
```

- The proxy's NGINX version and upstreams identify the outer TCP layer.
  Expect one API backend and three per ingress port.
- Check the DNS zone, cache and forwarder, then [query CoreDNS directly](#dns-forwarding-warning).
  A failed lookup with working IP access points towards service discovery.
- Match Traefik's provider and entry points to Service ports and ready
  EndpointSlices above. Expect three ServiceLB pods forwarding to the
  Traefik VIP and NodePort rules for both allocated ports. Missing rules
  on one node warrant comparing the same command on another.
- Use the [HTTP and internal tests](../labs/workload-basics.md#networking-and-ingress)
  only after manual workload setup. The platform checks require no test pod.

## Inspect node resources and metrics

Start with [API and node health](#verify-readiness-and-ingress). These
queries expose selected fields, avoiding a complete node dump.

```sh
lab_kubectl get nodes --show-labels
lab_kubectl get nodes -o json | jq -c '.items[] | {
  name:.metadata.name, taints:(.spec.taints // []), cordoned:(.spec.unschedulable // false),
  conditions:[.status.conditions[] | [.type,.status]], capacity:.status.capacity,
  allocatable:.status.allocatable, runtime:.status.nodeInfo.containerRuntimeVersion,
  podCIDR:.spec.podCIDR, backend:.metadata.annotations["flannel.alpha.coreos.com/backend-type"]}'
lab_kubectl -n kube-node-lease get leases -o custom-columns='NODE:.metadata.name,RENEWED:.spec.renewTime'
```

Check the control-plane label, architecture and taints before explaining
placement. A cordoned node can be Ready but unavailable for ordinary new
pods. Leases should keep renewing. If one stalls, inspect that container,
the kubelet listener and connectivity. Compare per-node allocations with
the [shared VM baseline](../architecture/kubernetes-cluster.md#initial-health-baseline).

```sh
date -u
lab_kubectl get apiservice v1beta1.metrics.k8s.io
lab_kubectl top nodes
lab_kubectl top pods -n kube-system --sum
lab_kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes |
  jq -c '.items[] | [.metadata.name,.timestamp,.window,.usage]'
lab_kubectl -n kube-system get pods -o custom-columns='POD:.metadata.name,REQUESTS:.spec.containers[*].resources.requests'
docker --context colima-project2027 stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}'
colima ssh --profile project2027 -- sh -c 'nproc; free -m; df -h /var/lib/docker'
colima ssh --profile project2027 -- vmstat 1 31 |
  awk '/^[[:space:]]*[0-9]+[[:space:]]/ {if (++n>1) idle+=$15} END {if (n!=31) exit 1; print "Mean CPU busy %",100-idle/30}'
```

- Record UTC and workload state. Expect the Metrics API to be Available.
  Repeat both `top` queries across several fresh sample windows. CPU in
  millicores measures recent use (1000m is one core). Pod totals can differ
  from rounded rows. Requests are scheduler inputs. If samples are stale
  or absent, check Metrics Server readiness, endpoints and kubelet access.
- Docker shows the outer containers, including the proxy. Check the VM
  itself for CPU count, available memory and free disk. The final pipeline
  skips headers and the since-boot row, averaging 30 one-second samples of
  non-idle CPU. If the guest tools change, verify the `id` column first.
- For memory pressure, compare available memory, pod working sets and
  requests. For disk pressure, compare `df` with image usage from
  `docker --context colima-project2027 system df`. Do not prune to diagnose.

### Separate historical warnings from active faults

```sh
lab_kubectl get events -A --field-selector type=Warning -o json |
  jq -r '.items[] | [.series.lastObservedTime // .lastTimestamp // .eventTime // .metadata.creationTimestamp,
    .involvedObject.name,.reason,.series.count // .count // 1] | @tsv' | sort
lab_kubectl -n kube-system get pods -o json |
  jq -r '.items[] | .metadata.name as $pod | .status.containerStatuses[]? |
    [$pod,.name,.ready,.restartCount,.lastState.terminated.finishedAt] | @tsv'
```

Compare the last occurrence and restart counts twice, several minutes
apart. Startup probe failures or a Helm retry followed by Ready pods and
completed Jobs can be historical. Increasing counts, pressure or missing
endpoints warrant checking the affected component. Events expire, so an
empty result gives no long-term guarantee.

### Compare a workload with the system baseline

Use the [Nginx exercise](../labs/workload-basics.md) to follow a Deployment down
to its pods and Service endpoints. Repeat the same measurements at two
replicas and after cleanup. A green `make status` covers the platform,
so check workload readiness and the HTTP response independently.
If replicas are missing, [distinguish quota rejection from a scheduling failure](../labs/workload-basics.md#diagnose-missing-replicas)
before troubleshooting the cluster or changing node settings.

## Stop and restart

After confirming ownership and obtaining approval, stop the cluster and
check for zero running servers and agents. This retains the containers.
Before [stopping the VM](colima.md#stop-the-lab), check for other workloads.

```sh
lab_k3d cluster stop project2027
lab_k3d cluster list project2027
```

To resume, ensure the VM is running, [verify the engine](#verify-the-engine)
and check that the [ports](#check-names-and-ports) are free. Skip startup
if already running. Expect 1/1 servers and 2/2 agents. Repeat the
[health checks](#verify-readiness-and-ingress) before accepting traffic.

```sh
lab_k3d cluster start project2027 --wait --timeout 5m
lab_k3d cluster list project2027
```

## Troubleshooting

### Wrong engine or duplicate cluster

A previous cluster was running on Docker context `colima` even though the
Kubernetes context and API URL looked correct. The lab was rebuilt on
`colima-project2027` and the original was retired after separate approval.
Its restart rollback is closed. An old entry in the default client file
can still reference the same URL with a different certificate authority.

If this recurs, freeze provisioning. Repeat [inventory](infrastructure-setup.md#2-identify-the-owner)
including stopped nodes. Compare the engine's publications with the client
URL. Record the server container ID and the namespace UID privately. On a
verified dedicated cluster use these queries.

```sh
docker --context colima-project2027 inspect -f '{{.Id}}' k3d-project2027-server-0
lab_kubectl get namespace kube-system -o 'jsonpath={.metadata.uid}{"\n"}'
```

These identities should survive an ordinary restart. A clean rebuild should
yield new ones. The same name or URL alone cannot prove ownership.

For a future move, obtain a reviewed plan specific to the actual source.
Verify [backups](#backup-and-rebuild) and pause writes. With downtime
approval stop only the verified source cluster, retain its containers
and release the three host ports. Use a new private client file on the
target. Verify identity, services and restart before accepting traffic.
If verification fails, stop the replacement, verify free ports, resume
the retained original on its own engine and check its original file,
UID and health. Reconcile any new data before switching back. Source
retirement needs separate approval. Make targets only the dedicated
engine and cannot retire a source on another daemon.

### DNS forwarding warning

If Colima reports a host port 53 conflict, first check CoreDNS readiness.
The following reads its Service IP and tests cluster DNS from the existing
server. Expect the address of the Kubernetes Service. This worked during
the first restart despite a host forwarding warning. Investigate failing
lookups through CoreDNS pods and endpoints before changing host listeners.

```sh
dns_ip=$(lab_kubectl -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
docker --context colima-project2027 exec k3d-project2027-server-0 nslookup kubernetes.default.svc.cluster.local "$dns_ip"
```

### Other symptoms

| Symptom | Diagnosis and recovery | Confirm |
| --- | --- | --- |
| A command is missing or versions differ | Check `type -a colima docker k3d kubectl jq yamllint` for missing or shadowed binaries. Review [installation](infrastructure-setup.md#1-install-tools-and-clone). | The expected executable is first for each tool. |
| Colima fails to start | Compare the profile files, check available RAM and disk, and check connectivity to the VM image provider. Leave other VMs untouched. | Repeat [engine verification](#verify-the-engine) and confirm the resource values. |
| Socket check fails or no cluster appears | [Verify the engine](#verify-the-engine). Confirm the correct Colima home and running profile. Avoid falling back to the active engine. | The two URIs agree and the lab inventory is correct. |
| Port allocated or cluster name taken | Repeat both listener checks and inspect stopped containers. Identify the owner and resolve the conflict separately. | Ports are free before creation, or the intended existing cluster is identified. |
| Creation timed out or image pull failed | Check registry connectivity and run `colima ssh --profile project2027 -- df -h` to inspect guest free space. K3d may roll back failed creation. Inspect the inventory before retrying. | The pinned release starts and all three nodes register. |
| Agent missing or API unreachable | Check [container status](#inspect-docker-containers-and-networking) and [startup markers and listeners](#investigate-the-control-plane-and-network). Inspect join errors privately on the affected node. | Repeat the API and node checks in [readiness checks](#verify-readiness-and-ingress). |
| TLS error after recreation | Check the server address and regenerate the isolated credentials in [temporary access](#temporary-session-access). Do not bypass API certificate checks. | The readiness endpoint returns `ok`. |
| Pods pending or restarting | Compare [warning times and restart counts](#separate-historical-warnings-from-active-faults) with [resource pressure](#inspect-node-resources-and-metrics). Address the reported scheduling, image or volume issue. | Expected replicas are ready and restarts stabilise. |
| Ingress refuses connections | Check the proxy mappings, Traefik rollout and ServiceLB pods. Distinguish a reachable 404 from a failed connection. | Both local probes receive HTTP responses. |

## Backup and rebuild

**Deletion can permanently destroy the control plane, Secrets and
node-local data.** For normal downtime use [stop and restart](#stop-and-restart).
Before a rebuild, check retained PVCs even for deleted StatefulSets.
For the single-file lab, [verify an external copy](../labs/storage-basics.md#back-up-and-restore-a-file).
Other workloads require their own consistent backup and recovery plan.
Never use deletion to repair a missing context, reconcile drift or move
another engine's cluster.

Verify the [owner](#verify-the-engine) and [health](#verify-readiness-and-ingress).
List namespaces, controllers, storage, mounted paths and custom resources.
The last command uses the [Helm client on PATH](helm.md#install-and-validate)
to list releases in all states without values.

```sh
lab_kubectl get ns
lab_kubectl get deploy,sts,ds,job,cronjob,pod,svc,ingress,pvc -A
lab_kubectl get pv,storageclass,volumeattachment
lab_kubectl get pods -A -o custom-columns='POD:.metadata.name,HOSTPATH:.spec.volumes[*].hostPath.path,CLAIM:.spec.volumes[*].persistentVolumeClaim.claimName'
kinds=$(lab_kubectl get crd -o name | cut -d/ -f2 | paste -sd, -)
[[ -n "$kinds" ]] && lab_kubectl get "$kinds" -A -o custom-columns='TYPE:.kind,NS:.metadata.namespace,NAME:.metadata.name'
helm list -A --kubeconfig="$KUBECONFIG" --kube-context=k3d-project2027
```

Expect packaged CoreDNS, local-path, Metrics Server, ServiceLB, Traefik
and K3s Helm components. Identify user configuration, RBAC, credentials
and custom resources separately. No PVs does not exclude host files or
external databases. Stop if inventory is incomplete. Preserve the reviewed
revision, uncommitted inputs, private client and VM configuration outside
Git. Back up required workload data independently and test restoration.
For exact cluster identity or history, require a tested datastore and
credential recovery plan first. A kubeconfig cannot restore a cluster.

Only with explicit approval and a verified dedicated target, run
`make cluster-delete`. Type `DELETE project2027 AND LOSE DATA` at the
prompt. Other answers cancel. This is irreversible. Keep the VM and
private client backups. Repeat [name and port checks](#check-names-and-ports)
and verify no matching resources remain. Investigate any leftovers
without pruning unrelated data.

For an approved rebuild, move the old client file aside first. Its credentials
are stale even though the URL is reused. Keep the standard path for the new
file, because the scripts for Argo CD, monitoring and backup read only that one.
Stop on any failure.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
mv "$KUBECONFIG" "$KUBECONFIG.old-$(date +%Y%m%d%H%M%S)" &&
  make preflight && make cluster-create && make status
```

To delete the Colima VM as well, or to reinstall the platform afterwards,
follow [shut down and rebuild](shutdown-and-rebuild.md). Repeat [full
verification](#verify-readiness-and-ingress), check the new UID, then
restore workloads and test their data. If provisioning fails, inspect
remaining objects before retrying the last reviewed configuration.

## End the session

Close the dedicated terminal to discard its environment changes. For a
manual session only, first remove its temporary client and schema copy.
This preserves persistent credentials and leaves the infrastructure running.

```sh
(
  set -eu
  [[ "${lab_dir:?}" == /private/tmp/project2027.???????? && -d "$lab_dir" && ! -L "$lab_dir" ]] || exit 1
  rm -f -- "$lab_dir/config" "$lab_dir/validated.yaml"
  rmdir "$lab_dir"
)
```
