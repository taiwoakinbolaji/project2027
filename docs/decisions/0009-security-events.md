# ADR 0009 — Separate audit access from runtime capture

Accepted on 2027-01-02.

## Decision

Use K3s [API auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/)
with [configuration drop-ins](https://docs.k3s.io/installation/configuration),
the existing server log volume, an isolated Alloy file reader on that
server and the current Alloy DaemonSet for the runtime JSON stream.
Use the existing monolithic [Loki ruler](https://grafana.com/docs/loki/latest/alert/)
for log alerts. Prometheus owns health and drop signals. Both route to
the same local Alertmanager. See the [runbook](../runbooks/security-events.md).

## Alternatives and constraints

The existing Alloy agents run as UID 473. The API creates logs as 0600
root. Granting every collector root or broad file capabilities would
expose unrelated files. A single tokenless reader keeps existing positions
and permissions intact. Only the new reader loses offsets on replacement.
It starts at the current end to avoid replay. Investigate gaps against
the protected rotated files. Losing the VM can lose both local histories.

We evaluated the [official Falco chart](https://github.com/falcosecurity/charts/tree/falco-9.2.2/charts/falco)
9.2.2 for Falco 0.45.2. The archive SHA-256 was
`b8a1aa984c3d513ab1639be760e6a07a9eb203d4da77a45a1512d382b6d3687d`.
Its loader and runtime mount options include wider node paths and a socket
directory. Use the full pinned upstream ARM64 image with its own rules and
container plugin, a minimal Kustomize Pod spec and no loader, artifact
updates, additional RBAC or response engine. Only the exact socket inode
is mounted. If containerd replaces it, verify metadata after an approved
pilot rollout. ARM64 child digest
`sha256:c2a978dfab3b1e0950f87bf5a0869ce6cd0e9a62af03a4f73f702cf9908d20d9`.

The [modern eBPF engine](https://falco.org/docs/concepts/event-sources/kernel/)
sees a kernel shared by every node. A single agent reduces duplicate
capture. Other-node metadata and kernel-wide visibility remain uncertain.
The logging project already permits DaemonSets. Its writers are trusted
node administrators. No automatic sync for this Application.
Keep the existing Restricted warning and audit labels. The scoped checks
in Git are review controls and cannot replace admission enforcement.
No Kyverno installation was found. Native admission policies remain intact.

On EKS use supported managed control plane audit export, independent
retention and protected log-reader roles. Confirm worker kernel and driver
compatibility per node group. Assess separate kernels and restricted compute
types individually. Use an independent notification receiver and test
failure and delivery. Do not transfer k3d paths or local socket grants.
