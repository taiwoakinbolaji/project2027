# ADR 0004 — Bootstrap Argo CD with Helm and auto-sync Nginx

Accepted for the dedicated K3d cluster.

## Ownership and flow

```text
operator ── Helm archive + local values ──> argocd namespace and CRDs
operator ── kubectl ──> namespace access, AppProject and Application
reviewed PR → protected main → repo server → Kustomize → controller
                                                            ↓
                                   Kubernetes API → platform-lab
```

GitHub Actions validates changes without cluster credentials. Argo CD
compares Git with live state periodically. The initial manual sync established
ownership. We now approve Nginx workload changes at PR review so the controller
can apply an out-of-sync revision without a second approval in the dashboard.
Self-healing stays off while we evaluate live drift and namespace policy
ownership. Pruning stays off to protect resources removed from Git.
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

Reuse the existing Nginx Kustomization. Its inline patch omits the Namespace
from desired output **before** comparison. It issues no namespace deletion.
[Annotation tracking](https://argo-cd.readthedocs.io/en/stable/user-guide/resource_tracking/)
preserves the existing instance label and selectors. The
[project](../../environments/local/projects/lab.yaml) permits one repository,
one local namespace and five namespaced kinds. The chart restricts cluster
reads. The [local bindings](../../environments/local/access.yaml) allow the UI
to view lab resources and the controller to create, patch or update the
five kinds there. No workload delete permission is granted. Treat access
to the Argo control namespace and protected Git branch as privileged.

At onboarding the namespace was empty, with no Helm application release,
PV or PVC to adopt. The first diff showed five creations. K3s retains its
three networking releases. Helm retains Argo CD. The storage StatefulSet,
diagnostic clients and security exercises have independent data or cleanup
requirements and remain manual. Avoid Helm and Argo CD writing the same
object. See [migration and recovery](../runbooks/argocd.md#ownership-and-recovery).
