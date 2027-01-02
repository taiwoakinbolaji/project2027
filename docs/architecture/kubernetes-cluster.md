# Local Kubernetes cluster

The [K3d definition](../../infrastructure/local/k3d-config.yaml) describes one
cluster named `project2027`. Its target is the dedicated [Colima Docker host](local-infrastructure.md).
See [ADR 0002](../decisions/0002-cluster-topology.md) for the topology decision
and the [K3d runbook](../runbooks/k3d.md) for creation and verification.

See the [traffic flow](#trace-a-request) for the API, ingress and internal paths
and the [component map](../../README.md#how-the-parts-fit-together) for what runs
on the cluster and who owns it.

The optional security pilot adds two collectors. The server writes bounded
metadata audit files to its Docker log volume and a dedicated Alloy reader
sends selected fields to Loki. One Falco agent observes the shared kernel
and the existing Alloy agents collect its JSON.
See [ADR 0009](../decisions/0009-security-events.md) for trust boundaries,
manual sync ownership and the limits of attribution.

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

On 28 December 2026 the dedicated Docker engine ran four containers for
the lab. Three ran K3s and one ran the K3d NGINX proxy. Docker runs the
outer containers. Each Kubernetes node has its own containerd socket and
manages the containers for its pods. A Docker image cached by Colima is
therefore not automatically available inside a pod.

To understand a deployment, follow one reconciliation cycle. A client
submits desired state to the API. The Deployment controller manages a
ReplicaSet, whose controller creates pods. The scheduler chooses a node
for each pending pod. That node's kubelet asks containerd to run it and
reports status back to the API. These components coordinate through API
objects and watches. Only the API server needs the Kubernetes datastore.

| Component | Verified placement and evidence | Responsibility |
| --- | --- | --- |
| API server | `server-0`, port 6443. Both health endpoints passed. | Authenticates and validates requests, serves watches and persists object changes. |
| Scheduler | K3s server startup marker and loopback listener 10259. System pods specify `default-scheduler`. | Considers requests, taints and placement constraints, then records bindings through the API. |
| Controller manager | K3s server startup marker and loopback listener 10257. | Reconciles desired and observed state, including ReplicaSets and nodes. |
| Datastore | Kine and SQLite startup markers plus open references to `/var/lib/rancher/k3s/server/db/state.db` on the server. | [Kine](https://github.com/k3s-io/kine) translates the etcd-compatible API to SQLite. The `etcd` checks in verbose readiness test this interface. Their names alone do not establish a running etcd cluster. |
| Kubelet | Server and both agents, v1.37.4+k3s1, port 10250. All three node leases renewed. | Watches assigned pods, monitors containers and reports resource statistics and conditions. |
| containerd | `2.3.8-k3s1` on every node, with a local CRI socket. | Pulls images and manages pod sandboxes and containers for kubelet. |
| kube-proxy | All three nodes. Startup logs selected iptables and each node had a `KUBE-SERVICES` chain. | Watches Services and EndpointSlices and programs forwarding to backends. |
| Flannel | All three nodes. VXLAN annotations, `flannel.1` and routes to the other pod subnets were present. | Provides the overlay for pod traffic between nodes. |

### Why the pod list differs from kubeadm

| Layer | This [K3s setup](https://docs.k3s.io/architecture) | Typical [kubeadm bootstrap](https://kubernetes.io/docs/reference/setup-tools/kubeadm/implementation-details/) |
| --- | --- | --- |
| Control plane | K3s manages embedded components. Inspect server startup markers, listeners and API behaviour. | The kubelet reads static pod manifests in `/etc/kubernetes/manifests`. Mirror pods normally appear in `kube-system`. |
| State | The single server uses SQLite through Kine. | Local etcd usually runs as a static pod. External etcd is also supported. |
| Networking | K3s runs kube-proxy and Flannel on the nodes and packages ingress and ServiceLB. | kube-proxy normally runs as a DaemonSet. The operator chooses the pod network and ingress implementation. |
| Scheduling | The server runs worker services and has no blocking taint. | A default control-plane taint normally keeps ordinary workloads off that node. |

Both expose the Kubernetes API. Missing scheduler or kube-proxy pods are
expected here. Listeners and logs establish placement, while Ready nodes
and converged workloads provide operational evidence. A read-only check
cannot demonstrate scheduling a brand-new pod or recovering a failed server.

## Networking and ingress

These addresses are a **29 December 2026** snapshot. The live cluster had
four system namespaces and no application Ingress. Rediscover addresses
and allocated ports using the [network checks](../runbooks/k3d.md#trace-the-network-layers)
after a rebuild. Only the local port mappings are part of our K3d contract.

| Node or proxy | Docker bridge address | Local pod subnet |
| --- | --- | --- |
| server-0 | 172.18.0.2 | 10.42.0.0/24 |
| agent-0 | 172.18.0.3 | 10.42.4.0/24 |
| agent-1 | 172.18.0.4 | 10.42.2.0/24 |
| serverlb | 172.18.0.5 | None |

- **Docker** connects the four outer containers on bridge
  `k3d-project2027` (`172.18.0.0/16`, gateway `172.18.0.1`) inside Colima.
  The Kubernetes InternalIPs match the three node container addresses.
- **Pods** use `10.42.0.0/16`. Traffic to a local pod goes through `cni0`.
  For a remote pod, Flannel routes the inner packet through `flannel.1`
  and wraps it in VXLAN between node IPs on the bridge. Observed VNI 1,
  UDP 8472, MTU 1450 and IP masquerading enabled. Flannel and kube-proxy
  run inside K3s v1.37.4+k3s1 on each node.
- **Services** use virtual IPs in `10.43.0.0/16`. An EndpointSlice links
  a Service to backend addresses, port numbers and readiness. Kube-proxy
  watches these objects and installs iptables rules. A connection to a
  ClusterIP is translated to an eligible backend. DNS resolves the name
  independently of the backend's health.

### Trace a request

```text
Mac, loopback only                 Colima and the K3d Docker bridge
127.0.0.1:6445 ───► serverlb:6443 ───► server-0:6443 (Kubernetes API)
127.0.0.1:8443 ───► serverlb:443  ───► node:443 ───► Traefik websecure:8443
127.0.0.1:8080 ───► serverlb:80   ───► node:80  ───► Traefik web:8000
                                                       │
                       Nginx HTTP route                │ Host nginx.lab.test
                                                       ▼
                                      Ingress / → nginx Service port 80
                                                       │ EndpointSlice lookup
                                                       ▼
client pod ───► nginx ClusterIP:80 ──► kube-proxy ──► Nginx pod:80
    │                                                  ▲
    ├────────── direct pod IP over Flannel ─────────────┘
    └────────── kube-dns:53 ───► CoreDNS returns the Service IP
```

1. **K3d proxy.** `k3d-proxy:5.9.0` runs NGINX 1.29.3. Its TCP configuration
   selects only the server for the API and all three nodes for ports
   80 and 443. The proxy cannot select an HTTP backend by hostname.
2. **K3s LoadBalancer.** [ServiceLB](https://docs.k3s.io/networking/networking-services)
   uses three klipper-lb v0.4.18 pods to reserve host ports 80 and 443.
   Their configured destination is Traefik's Service `10.43.125.99`.
   The three node addresses are also advertised as load-balancer VIPs.
   For packets arriving with those destination IPs, kube-proxy rules can
   intercept traffic directly. The ServiceLB pod need not be a packet hop.
   The Service also allocates NodePorts 32637 and 32105. K3d publishes
   the host ports, leaving these NodePorts inside the VM.
3. **Traefik.** One 3.8.1 replica had ready endpoint `10.42.2.6` on
   8000 and 8443. The default class `traefik` maps to
   `traefik.io/ingress-controller`. Its Kubernetes Ingress provider
   accepts empty Services. The [Nginx route](../../applications/nginx/ingress.yaml)
   selects only the HTTP `web` entry point. K3s owns the shared controller.
   The route stays with the application because its host and backend
   Service belong to Nginx. Shared controller settings live in
   [traefik.yaml](../../environments/local/traefik.yaml).
   Traefik resolves the named Service and normally [targets pod IPs directly](https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/ingress/).
   The diagram's Service lookup describes configuration, while an internal
   client connecting to the ClusterIP actually uses Service forwarding.
4. **DNS.** CoreDNS 1.15.0 serves `cluster.local` and reverse zones through
   `kube-dns` at `10.43.0.10` on UDP/TCP 53, backed by `10.42.4.5`.
   Its Corefile reads NodeHosts, configures a 30-second cache and forwards
   other queries via `/etc/resolv.conf`. The in-cluster API name resolved
   to `10.43.0.1` (443 → `172.18.0.2:6443`). Metrics Server also had
   a ready endpoint (`10.43.242.11:443` → `10.42.2.5:10250`).

### Argo CD over local HTTPS

```text
Mac https://argocd.localhost:8443 → 127.0.0.1:8443 → K3d :443
  → Traefik websecure → HostSNI(`argocd.localhost`) → argocd-server:443
  → Argo CD server pod :8080 (TLS termination and authentication)
```

The browser sends the hostname using Server Name Indication (SNI) in the
TLS handshake. Traefik's [TCP router](https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/crd/tcp/ingressroutetcp/)
passes the encrypted stream to the backend. An HTTP Host header alone does
not select this route. The Mac resolves the hostname locally, independently
of CoreDNS. The K3d loopback binding limits access from outside the host.
Other pods can still reach cluster services. Keep authentication enabled.
See [dashboard setup](../runbooks/argocd.md#local-dashboard-and-repository-access).

The [private CA](../decisions/0006-local-pki.md) signs four independent
leaves. Argo CD manages the signed chart workloads and Certificate objects.
The operator controls the issuer and admission chain. cert-manager writes
TLS Secrets. Traefik terminates the three monitoring names and Argo CD
terminates its own. Neither route changes the loopback publication.
See [internal paths and trust](../runbooks/tls.md#trust-boundaries).

### K3d and Amazon EKS

| Layer | This K3d lab | Typical EKS with the AWS controllers |
| --- | --- | --- |
| Pod addresses | Flannel overlay on a Docker bridge | [Amazon VPC CNI](https://docs.aws.amazon.com/eks/latest/userguide/managing-vpc-cni.html) assigns VPC addresses through network interfaces. Plan subnet capacity. |
| Service discovery | CoreDNS and virtual ClusterIPs | The same Service and DNS concepts apply. Pod routing and Service address space remain distinct. |
| Ingress | Loopback → K3d → Traefik | The [AWS Load Balancer Controller](https://docs.aws.amazon.com/eks/latest/userguide/aws-load-balancer-controller.html) can provision an ALB for an appropriate Ingress or an NLB for a LoadBalancer Service. Targets may be instances or pod IPs. |
| Reachability | One VM, no public DNS, local port publications | Scheme, subnets, routing and security groups determine exposure. A local hostname and Traefik class do not provision an AWS endpoint. |

### Network isolation and required flows

The [K3s controller](https://docs.k3s.io/networking/networking-services#network-policy-controller)
uses kube-router's policy library. Flannel delivers packets and kube-proxy
translates Services. Neither a NetworkPolicy object nor a forwarding hook
alone proves enforcement. See [live tests](../runbooks/security-basics.md#platform-network-isolation).

North-south requests enter over loopback through K3d and Traefik. The
upstream connection originates from Traefik. East-west traffic between
Pods, including scrapes, usually bypasses ingress authentication. Apply
least privilege at both ends and still require identity checks, TLS and
RBAC where supported. Anyone who can create Pods with trusted labels can
imitate a peer. A label is no substitute for authentication.

On 1 January 2027 the dedicated cluster had nine namespaces, 27 Services
and 27 EndpointSlices. The CIDRs and node addresses above still matched.
The matrix pairs observed Service and endpoint ports with the pinned
configuration. Use the runbook to rediscover IPs and verify real traffic.
Port declarations alone do not prove a listener is reachable.

Keys below are namespace abbreviations followed by `app.kubernetes.io/name`.
K = kube-system, A = argocd, M = monitoring, L = logging, S = sealed-secrets,
P = platform-lab. A names include the prefix `argocd-` and instance
`argocd`. K DNS uses `k8s-app=kube-dns`, Metrics Server uses
`k8s-app=metrics-server` and the provisioner uses `app=local-path-provisioner`.
Operator means M/kube-prometheus-stack-prometheus-operator.
A single port means Service and backend agree unless marked direct.
TCP unless specified. The last column gives source egress / destination
ingress. Open means no applicable restriction in that direction.
Host means the path crosses a node boundary with implementation-specific
filtering. Rules describe required paths, including configured but idle ones.

| Source | Destination | Service → backend and purpose | Egress / ingress |
| --- | --- | --- | --- |
| Cluster DNS clients | K/DNS | kube-dns 10.43.0.10, UDP and TCP 53, cluster.local | L and M/grafana DNS allowances, other DNS clients open / open |
| K/DNS | Node-configured upstream resolvers | UDP/TCP 53 for other zones | open / external |
| A/server, A/application-controller, Redis install hook, K/DNS, K/traefik, K/metrics-server, K/local-path-provisioner, Operator, M/prometheus, M/kube-state-metrics, M/prometheus-node-exporter proxy, S/sealed-secrets | default/kubernetes | 10.43.0.1:443 → 172.18.0.2:6443, authenticated discovery, watches, delegated auth or reconciliation | open or host / host |
| API aggregation and proxy | K/metrics-server, S/sealed-secrets | 443 → 10250 for metrics, 8080 → 8080 for certificate and validation | host / open or server Flannel 10.42.0.0/32 |
| K/metrics-server, M/prometheus | Three kubelets | direct 10250 resource metrics, kubelet and cAdvisor | open / host |
| Host → K/ServiceLB (svccontroller.k3s.cattle.io/svcname=traefik) | K/traefik | 8080 → 80 → 8000 and 8443 → 443 → 8443 | host / open |
| K/traefik | P/nginx, A/server | nginx 80 and argocd-server 443 → 8080 TLS passthrough | open / open for Nginx, Traefik only for Argo UI |
| K/traefik | M/grafana, M/prometheus, M/alertmanager | 80 → 3000, 9090, 9093 for HTTPS backends | open / matching Traefik Pod and namespace |
| A/server, A/application-controller, A/applicationset-controller (zero replicas) | A/repo-server | 8081 manifest generation | open / Helm client list |
| A/server, A/application-controller, A/repo-server | A/redis | 6379 cache | open / Helm client list |
| A/repo-server | GitHub and chart hosts below | 443 Git fetch and Helm retrieval | open / external |
| M/prometheus | A/application-controller, A/server, A/repo-server | direct 8082, 8083, 8084 scrape | open / M namespace for controller and repo, M/prometheus for server |
| M/prometheus | K/traefik, S/sealed-secrets, L/alloy | direct 9100, 8081, 12345 scrape | open / K open, S and L allow M/prometheus |
| M/prometheus | API server and M/prometheus-node-exporter | direct 6443 and node IP 9100 HTTPS, exporter proxy → loopback 8100 | open / host |
| M/prometheus | Operator, M/kube-state-metrics, M/prometheus and M/alertmanager reloaders | 8080 metrics on each backend | open / M/prometheus |
| M/prometheus | M/grafana, M/prometheus, M/alertmanager | 80 → 3000, 9090, 9093 metrics and alerts | open / M/prometheus |
| M/grafana | M/prometheus | lab-prometheus 9090 data source | explicit / M/grafana |
| M/grafana, M/prometheus | L/loki and M/tempo | 3100 and 3200 query and scrape | M/grafana explicit, M/prometheus open / matching M clients |
| K/traefik | L/alloy | 4318 HTTP traces, 4317 gRPC also permitted by bootstrap | open / K/traefik |
| L/alloy | L/loki and M/tempo | 3100 log writes, 4317 OTLP spans | explicit / L/alloy |
| L/audit-reader | L/loki | 3100 filtered API audit records | explicit / L/audit-reader |
| M/prometheus | L/audit-reader and L/falco-pilot | direct 12345 and 8765 security scrapes | open / M/prometheus |
| L/loki | M/alertmanager | lab-alertmanager 9093 security alerts | explicit / L/loki |
| L/loki | L/loki | gRPC 9095, also Service 9096 → 9095 | explicit / L/loki |

**Ownership and limits.** The [monitoring Application](../../observability/prometheus/resources/network.yaml)
owns monitoring ingress, Grafana egress and Tempo's no-egress policy. Its default deny
covers ordinary Pods, including future ones. Operator-generated Pods use
the observed Prometheus and Alertmanager labels. One Alertmanager replica
needs no peer mesh on 9094. The Operator admission webhook is disabled.
Only Node Exporter uses host networking. Preserve its TLS, token checks
and restricted node access. Alloy uses node-mounted logs but Pod networking.
Neither host processes nor traffic from the local node should be treated
as isolated by these rules. Kubelet probes and port forwarding are poor
tests of Pod isolation.

The operator owns [logging](../../environments/local/logging/network.yaml)
(both directions with shared DNS) and [sealing](../../environments/local/sealed-secrets/namespace.yaml)
(ingress only). Re-verify the API source /32 on a rebuild. The monitoring
AppProject is the only workload project permitted to write policies.
Nginx serves static files with no API token. Its shared lab deliberately
supports direct client and scheduling exercises. Keep both directions
open pending an operator-owned lab policy design. Preserve K3s components,
packaged installer Jobs, default, kube-public and kube-node-lease. No
CronJobs were observed. The cert-manager admission webhooks also require
API server access to their Service. See the [certificate runbook](../runbooks/tls.md).

[Helm bootstrap](../../bootstrap/argocd/values.yaml) owns Argo ingress.
The upstream metrics selector accepts a namespace only for controller
and repo server. Treat monitoring writers as trusted. Redis and repo
ports use the chart's named container ports. No external Dex, OAuth,
ApplicationSet webhook traffic or external certificate service is required
today. The controller still uses the API. Neither named policy ports nor
authentication by themselves limit outgoing connections.

**Grafana egress.** The existing [Grafana policy](../../observability/prometheus/resources/network.yaml)
permits only DNS and the three [configured data sources](../../observability/grafana/values.yaml)
for ordinary Pod traffic. The current install has local authentication,
mounted dashboards, SQLite, no API token and no discovery sidecars.
External plugin downloads, OAuth, remote renderers and notification APIs
would require a separate review. DNS access itself can disclose query names.
No Pod policy can guarantee isolation from its own node.

**External dependencies.** The active [AppProjects](../../environments/local/projects/)
use github.com, prometheus-community.github.io, grafana.github.io,
grafana-community.github.io and bitnami.github.io. Redirects and asset
CDNs can change addresses. Image pulls are node operations. Alertmanager's
local receiver does not deliver to Slack or SMTP. Map new destinations
before enabling them. Avoid freezing DNS answers or allowing the entire
internet on port 443. Standard policies have no FQDN filtering. API
egress would require checking whether each node sees the Service VIP or
translated endpoint and verifying all discovery and recovery paths.
Until then preserve controller egress and RBAC.

For a future comparison, study Cilium DNS policies with Hubble flow
visibility, Calico enforcement and logging, and Amazon VPC CNI policy
support on the chosen EKS node types. Evaluate controlled egress proxies
or AWS Network Firewall for external destinations. None is installed.

## Security boundaries

The [readiness collector](../decisions/0008-private-readiness.md) runs
on the Mac. It reads the dedicated API, k3d node metadata, VM capacity,
local monitoring endpoints and host recovery records. The output stays in
the operator directory. GitHub Actions tests the assessment logic and
rendered desired state. Argo CD retains workload ownership. Neither system
receives the live inventory or the private client configuration.

The [workload identity audit](../runbooks/security-basics.md#workload-identity-audit)
records current bindings, token projections and exceptions. Separate the
following trust boundaries when interpreting those results.

**Human access.** The dedicated kubeconfig references a client certificate
and private key. K3s authenticates this operator as `system:admin` in
`system:masters`. This is break-glass authority, including the ability to
bypass ordinary RBAC checks. Never share it with a Pod, GitHub Actions or
a routine multi-user team. A future human OIDC integration would validate
an external issuer, signature, audience and expiry and map user and group
claims to RBAC subjects. The local service account issuer's discovery
endpoint does not establish external human SSO.

**Workload access.** A ServiceAccount identifies a namespace and a name.
For [projected credentials](https://kubernetes.io/docs/reference/access-authn-authz/service-accounts-admin/)
kubelet uses TokenRequest for a Pod-bound token and refreshes it.
An audience identifies the intended recipient. A token meant for the API
should not double as a cloud credential. Clients must reload rotated files.
A long-lived token Secret can outlive the Pod and be reused if copied.
The Pod automount setting overrides the account default. Explicit projections
still work with automount disabled. Check actual volumes and container mounts.

**Future AWS boundary.** [EKS workload identity](https://docs.aws.amazon.com/eks/latest/userguide/service-accounts.html)
can supply temporary AWS credentials independently of Kubernetes RBAC.
With IRSA, trust the cluster OIDC provider in an IAM role, constrain
`sub` to one namespace/account and `aud` to `sts.amazonaws.com`, and let the SDK
exchange the projected token with STS. With EKS Pod Identity, associate a
cluster, namespace and account with a role trusting `pods.eks.amazonaws.com`.
The agent delivers temporary credentials to supported SDKs. Limit association
and pass-role rights. In either model scope IAM actions to required resources,
restrict node credential access and control who can deploy as the account.
Neither mechanism is configured on K3d.

- **API access.** The API server authenticates an identity, authorizes
  the verb and resource, then applies admission checks to writes. A caller
  can have Pod creation rights and still fail Pod Security or quota checks.
  [K3s Secrets encryption](https://docs.k3s.io/cli/secrets-encrypt) reported
  disabled. Treat datastore copies and VM backups as sensitive.
  [Sealed Secrets](../runbooks/security-basics.md#sealed-secrets) protects Git
  inputs. Private keys and generated Secrets still depend on RBAC, node
  isolation and the same K3s datastore boundary.
- **Runtime.** The [Pod setting takes precedence](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/).
  CoreDNS, metrics-server, local-path-provisioner and Traefik had projected
  tokens. Traefik explicitly used non-root and RuntimeDefault. CoreDNS
  added `NET_BIND_SERVICE`. The three ServiceLB pods added `NET_ADMIN`
  for networking and disabled token mounting. System requirements vary.
  Preserve kube-system and its namespace labels. See the [platform policy and exceptions](../runbooks/security-basics.md#platform-pod-security)
  for per-namespace admission and host access requirements.
- **Traffic.** Flannel supplies routes. The [embedded K3s policy controller](https://docs.k3s.io/networking/networking-services#network-policy-controller)
  uses kube-router's policy library to program node filtering. All three
  nodes showed controller startup and `KUBE-ROUTER` hooks. Rules can outlive
  a controller. The original system-only baseline predates the platform policies.
  Verify enforcement with the isolated security exercise. RBAC protects API calls and
  cannot filter pod-to-pod HTTP.

## Packaged services and storage

In the initial K3s baseline the only namespaces were `default`, `kube-system`, `kube-public` and
`kube-node-lease`. Four Deployments had one available replica each. One
ServiceLB DaemonSet had three Ready pods. The seven running system pods
were distributed as follows.

| Component and observed image version | Placement | Communication |
| --- | --- | --- |
| CoreDNS 1.15.0 | agent-0 | Watches Kubernetes objects and serves DNS through `kube-dns` on TCP/UDP 53. |
| Local Path Provisioner v0.0.38 | agent-0 | Watches claims and provisions storage on the consumer's selected node. Its own pod location does not determine every volume's location. |
| Metrics Server v0.9.1 | agent-1 | Scrapes kubelets and serves the aggregated `metrics.k8s.io` API used by `kubectl top`. |
| Traefik 3.8.1 | agent-1 | Watches routes, Services and endpoints and forwards matching requests. |
| ServiceLB v0.4.18 | One pod per node | Two containers per pod implement port 80 and 443 forwarding for Traefik. |

K3s reported 14 AddOns and three HelmChart objects. The Gateway API CRDs,
Traefik CRDs and Traefik installation Jobs all completed. Helm reported
three deployed releases at this baseline and there were no HelmChartConfig overrides.
The later [Argo CD bootstrap](../decisions/0004-local-gitops.md) adds a
separate operator-managed Helm release outside the K3s add-ons.
The live Traefik image was 3.8.1 while the chart advertised app version
3.7.19. Use the running image for the binary inventory. Chart metadata
alone does not tell you which image is running.

### Where local data lives

As of 2 January 2027 four claims share the VM disk. A Mac process reads
the K3s and Grafana SQLite databases via Colima SSH and encrypts a
[recovery set](../runbooks/disaster-recovery.md) outside the VM. Only
numeric status returns to node-exporter. Prometheus, Loki and Tempo
history remains local. See the [storage decision](../decisions/0007-local-recovery.md).

On 29 December 2026 the only StorageClass was the default
[`local-path`](https://docs.k3s.io/storage). Its provisioner
`rancher.io/local-path` was Ready on agent 0. No PV, PVC, CSI driver or
snapshot API was present. The configured base directory had not yet been
created on any node. The [storage exercise](../runbooks/storage-basics.md)
discovers the selected node and exact directory after provisioning.

1. A **StorageClass** selects a provisioner and defines binding and reclaim
   behaviour. A **PersistentVolumeClaim** (PVC) is the application's
   namespaced request for storage. A **PersistentVolume** (PV) is a
   cluster-scoped object describing the backing storage and its placement.
2. With [WaitForFirstConsumer](https://kubernetes.io/docs/concepts/storage/storage-classes/#volume-binding-mode),
   the scheduler considers the consuming pod before provisioning. A PVC
   alone can remain Pending. The **provisioner** uses a helper pod to
   create a directory on the selected node and creates a PV with node
   affinity. After binding, kubelet mounts the path into the pod.
3. The live `local-path-config` node map assigns unlisted nodes the same
   base path. Each K3d node has its own read-write Docker volume mounted
   at `/var/lib/rancher/k3s`. All three volumes use the same underlying
   Colima filesystem. The observed device was `/dev/vdb1` with 98 GiB
   total and 91 GiB free. The diagram shows the expected first claim.

```text
storage-demo-0  /data/persistence.txt
  └─ PVC platform-lab/data-storage-demo-0 → bound PV and node affinity
      └─ selected K3d node /var/lib/rancher/k3s/storage/<PV directory>
          └─ Colima /var/lib/docker/volumes/<node volume>/_data/storage/…
              └─ shared Linux VM disk on the Mac
```

The helper creates the claim directory with mode 0777 and restricts its
parent to 0700. Mount access can still permit writes by other processes
using that claim. Use only synthetic data. The provisioner does
[not enforce a per-directory capacity limit](https://github.com/rancher/local-path-provisioner#cons).
The 256 MiB request is provisioning metadata. Monitor shared free space.

### Identity, retention and failure boundaries

The [StatefulSet](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
gives each replica a stable ordinal. Its `data` template creates a separate
claim per ordinal. The governing headless Service supplies DNS identity.
The pod name survives replacement, but its UID changes. Reuse of the
bound claim is what preserves the file. `ReadWriteOnce` permits a writable
mount on one node and can allow multiple pods there. It provides no
application lock or replication.

| Event | Expected outcome |
| --- | --- |
| Pod replacement | Same claim and PV, scheduled back to the volume's node. |
| Scale down or delete the demo StatefulSet | Both explicit claim retention settings are `Retain`. The PVC stays Bound for a later restart. |
| Delete a claim, including via namespace deletion | The PV's [reclaim policy](https://kubernetes.io/docs/concepts/storage/persistent-volumes/#reclaiming) applies. Here `Delete` normally removes the PV and invokes directory teardown. `Retain` leaves a Released PV and data for manual recovery. |
| Node unavailable or removed | The pod may remain Pending. A replacement node with the same name can have an empty disk. Check volume identity before recovery. |
| Cluster deletion or VM loss | Cluster metadata and node volumes may be lost. Leftover Docker volumes have no guaranteed automatic reattachment. Neither retention setting supplies an independent copy. |

### Storage choices for EKS

These are future options. The lab provisions no AWS resources.

| Decision | Lab local-path | [Amazon EBS CSI](https://docs.aws.amazon.com/eks/latest/userguide/ebs-csi.html) | [Amazon EFS CSI](https://docs.aws.amazon.com/eks/latest/userguide/efs-csi.html) |
| --- | --- | --- | --- |
| Placement | Node directory, one VM failure domain | Independent block volume, attach a replacement node in the [same Availability Zone](https://docs.aws.amazon.com/ebs/latest/userguide/ebs-volumes.html) | Shared network filesystem via mount targets. [Regional spans zones](https://docs.aws.amazon.com/efs/latest/ug/features.html). One Zone stores data in one AZ. |
| Access | RWO in this lesson | Typically RWO for a filesystem | ReadWriteMany for concurrent mounts. Manage permissions and concurrent writes. |
| Growth | Expansion unset and disabled here | Grow supported volumes and filesystems via PVC expansion with a compatible driver and class. No shrink. | [Elastic consumption](https://github.com/kubernetes-sigs/aws-efs-csi-driver). A PVC size is a placeholder. |
| Recovery | File copies outside the VM | EBS snapshots restore to new volumes. Kubernetes snapshots require the CSI snapshot controller and APIs. | Use [AWS Backup](https://docs.aws.amazon.com/efs/latest/ug/awsbackup.html) and rehearse file or filesystem recovery. Do not assume EBS-style CSI snapshots. |
| Cost drivers | Shared Mac disk and separate backup capacity | [Provisioned capacity, performance and snapshots](https://aws.amazon.com/ebs/pricing/) | [Stored bytes, storage class, throughput, access and transfers](https://aws.amazon.com/efs/pricing/) plus backups |

## Initial health baseline

Measured on **28 December 2026, 21:48–21:51 UTC** with system workloads
only. Use the [inspection procedure](../runbooks/k3d.md#inspect-node-resources-and-metrics)
to compare like-for-like samples. These readings are observations, not
alert thresholds or a load test.

| Node | Role | Pod subnet | CPU across three samples | Memory working set |
| --- | --- | --- | --- | --- |
| `server-0` | Control plane, schedulable | `10.42.0.0/24` | 100–162m | 738–765 MiB |
| `agent-0` | Worker | `10.42.4.0/24` | 46–62m | 155–156 MiB |
| `agent-1` | Worker | `10.42.2.0/24` | 58–65m | 290–292 MiB |

Every node was Ready, uncordoned and untainted. MemoryPressure,
DiskPressure and PIDPressure were false. All carried Linux, ARM64, hostname
and K3s instance-type labels. Only the server had the control-plane role
label. An agent displayed as `<none>` in the roles column is still a worker.

### Count the shared VM once

Each kubelet advertised **4 CPUs, 8,112,468 KiB memory and 110 pod slots**
as both capacity and allocatable. Ephemeral storage was about 97.9 GiB
capacity and 93.0 GiB allocatable per node. Allocatable is the scheduler's
budget before subtracting pod requests. It is not current free memory.

Summing the three reports would suggest 12 CPUs and about 23.2 GiB RAM.
All nodes share **one VM with four vCPUs, 8 GiB RAM and one 100 GiB runtime
disk**. Its Linux guest saw 7,922 MiB of memory, 1,291 MiB used and 6,630
MiB available. CPU averaged 6% busy over 30 one-second intervals. The Docker
filesystem reported 1.6 GiB used and 92 GiB available. The VM is the failure
domain. Losing the sole server also interrupts control-plane operations.

The [Metrics API](https://kubernetes.io/docs/tasks/debug/debug-cluster/resource-metrics-pipeline/)
reported 16–18m CPU and 184 MiB for system pods in two summed samples.
CPU is a rate over a recent window. Memory estimates the working set.
Docker, Linux and embedded K3s processes also use resources. Pod, node,
Docker and guest samples overlap and use different accounting windows.
Do not add those layers together. Only CoreDNS and Metrics Server specified
CPU and memory requests in the running pods, totalling 200m and 140 MiB.
Plan new workloads against VM headroom and measured demand.

### Warning assessment

The 13 retained warning records at first inspection were last observed
between 20:52 and 20:55 UTC during creation and the earlier planned restart.
They included initial disk capacity reporting, node reboots, probe failures,
a Helm retry, temporary load balancer unavailability and a failed pod
sandbox while Flannel's subnet file was missing. Traefik and ServiceLB
accounted for seven historical container restarts. Counts stayed stable
across repeat checks. All nodes had subnet files and routes, the controller
replicas converged, DNS and ingress responded and no active pressure was
observed. By 21:57 UTC the warning list was empty while the restart counts
were still visible. Events expire. Use their timestamps and changes in
restart counts to distinguish startup problems from ongoing failures.

## Placement and budgets beyond the lab

The [manual scheduling lab](../runbooks/workload-basics.md#scheduling-lab)
uses existing hostname labels. Separating replicas across K3d containers
still leaves them on one VM. For production, version labels and taints in
the node pool definition so replacement nodes inherit them. For example,
[EKS managed node groups](https://docs.aws.amazon.com/eks/latest/APIReference/API_CreateNodegroup.html)
accept both at provisioning. Select stable pool capabilities and actual
failure domains instead of individual machine names. These are future
design considerations only.

| Workload | Placement and capacity decision |
| --- | --- |
| Kafka | Spread brokers over hosts and zones compatible with volume topology. Allow room for recovery and maintenance. |
| AI inference | Measure peak model memory and startup demand. Prefer suitable pools and budget for a second model copy during updates. |
| GPU node groups | Request advertised GPU resources explicitly. Pair hardware affinity with a matching pool toleration. A toleration alone allocates no GPU. |
| Monitoring | Check that node collectors can run on each intended pool. Allow space for replacement collectors and growth in metrics volume. |
| Shared EKS | Set namespace quotas and defaults per tenant, allow rollout headroom and size pools for simultaneous requests. Use RBAC and network policy for access boundaries. |
