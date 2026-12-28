# Local Kubernetes cluster

The [K3d definition](../../infrastructure/local/k3d-config.yaml) describes one
cluster named `project2027`. Its target is the dedicated [Colima Docker host](local-infrastructure.md).
See [ADR 0002](../decisions/0002-cluster-topology.md) for the topology decision
and the [K3d runbook](../runbooks/k3d.md) for creation and verification.

```text
Mac loopback                   Colima VM · Docker network k3d-project2027
                               ┌──────────────────────────────────────────────┐
kubectl  127.0.0.1:6445 ──────►│ serverlb :6443 ──► server-0 API             │
HTTP     127.0.0.1:8080 ──────►│ serverlb :80   ──► ServiceLB ──► Traefik    │
HTTPS    127.0.0.1:8443 ──────►│ serverlb :443  ──► ServiceLB ──► Traefik    │
                               │                                              │
                               │ K3s nodes    server-0   agent-0   agent-1    │
                               └──────────────────────────────────────────────┘
```

## Configuration contract

| YAML field | Meaning |
| --- | --- |
| `apiVersion: k3d.io/v1alpha5`, `kind: Simple` | Select the declarative input format recognised by K3d v5.9.0. K3d consumes this file locally. |
| `metadata.name: project2027` | Sets the cluster name. K3d prefixes its generated context and Docker objects with `k3d-`. |
| `servers: 1`, `agents: 2` | Create one control-plane node and two additional workers. |
| `image` | Pin the same K3s release and immutable image index for all three nodes. |
| `kubeAPI.host` | Advertise `127.0.0.1` in the generated client configuration. |
| `kubeAPI.hostIP` | Bind the API publication to IPv4 loopback. |
| `kubeAPI.hostPort: "6445"` | Publish the API on TCP 6445. The schema expects a string. |
| `ports[].port` | Map loopback TCP 8080 to 80 and 8443 to 443 for HTTP and HTTPS. |
| `ports[].nodeFilters: [loadbalancer]` | Publish both ingress mappings once on the K3d proxy. |
| `options.k3d.wait: true`, `timeout: 5m` | Bound the initial K3d startup wait. Check all nodes and system workloads separately. |
| `options.kubeconfig.updateDefaultKubeconfig: false` | Keep credentials out of the user's default kubeconfig. |
| `options.kubeconfig.switchCurrentContext: false` | Leave the user's selected cluster alone. Operators specify `k3d-project2027` explicitly. |

## Release selection

K3d v5.9.0 defaults to K3s v1.35.5-k3s1. The installed kubectl v1.38.0
is three minor versions ahead of that API. The [Kubernetes skew policy](https://kubernetes.io/releases/version-skew-policy/#kubectl)
allows one. We selected the stable [K3s v1.37.4+k3s1 release](https://github.com/k3s-io/k3s/releases/tag/v1.37.4%2Bk3s1)
with Kubernetes v1.37.4 and the standard K3s components.

The [Docker Hub tag](https://hub.docker.com/v2/repositories/rancher/k3s/tags/v1.37.4-k3s1)
uses a hyphen in place of the plus sign. Its index digest is pinned in YAML.
The index includes a Linux ARM64 manifest with digest
`sha256:b4ed38822387a3b1d75b7ac8aaa9edffaa712e6a20382c77842e6a0ebf2230eb`.
Docker selects that variant on the M3 guest. The tag identifies the release
for reviewers and the digest fixes the content. The [v5.9.0 schema](https://github.com/k3d-io/k3d/blob/v5.9.0/pkg/config/v1alpha5/schema.json)
accepts the image reference. Verify the running node versions and Docker
placement using the [setup guide](../runbooks/infrastructure-setup.md).

## Control plane and workers

The server runs the API server, scheduler and controller manager. The API
validates requests, the scheduler places pods, and controllers reconcile
desired state. The [single-server K3s default](https://docs.k3s.io/architecture)
uses embedded SQLite. Losing this server interrupts control-plane operations.
Already running workloads on the agents may continue without reconciliation.

Both agents and the schedulable server run kubelet, containerd and kube-proxy.
Kubelet manages pods, containerd runs their containers and kube-proxy implements
Service forwarding. Docker runs the outer K3d containers. K3s uses its own
containerd inside each node. An image in the Colima Docker cache is therefore
not automatically available to pods.

## Networking and ingress

K3d creates a Docker bridge for node traffic and a separate NGINX proxy
container, `k3d-project2027-serverlb`. It does not count as a fourth node.
Flannel connects pod networks across nodes, while CoreDNS resolves service
names. The K3s defaults also include network policy support and Metrics Server.
No component disable flags or replacement add-ons are configured.

Colima forwards the Docker-published ports to macOS. The proxy routes API
traffic to the server on 6443. Ingress follows a different path through
[K3s ServiceLB and Traefik](https://docs.k3s.io/networking/networking-services).
ServiceLB exposes the Traefik Service on node ports 80 and 443. Traefik
routes matching requests to application Services. An unmatched request can
return HTTP 404 before any application exists. The loopback mappings provide
local access only. Verify host listeners after creation.

## Storage and limits

The default [local-path provisioner](https://docs.k3s.io/storage) creates
node-local volumes. A bound volume depends on its node. Stopping preserves
the containers, while deletion can destroy the SQLite database and volume
contents. No external data mount or backup is defined. The Docker image
import volume is separate from persistent workload storage.

All nodes, the proxy, Docker and Linux share **four vCPUs, 8 GiB RAM and
one 100 GiB runtime disk**. Per-node capacity reports can count the same
resources multiple times. Budget requests against the VM total and leave
room for system services. Node placement exercises are useful here, but
one VM failure takes down all nodes and the API.
