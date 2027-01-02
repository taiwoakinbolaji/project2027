# ADR 0002 — One K3d cluster with one server and two agents

Accepted on 2026-12-28 for the local lab. Verified on the dedicated Colima profile.

## Context

[ADR 0001](0001-local-platform.md) assigned the Docker host to Colima and the
Kubernetes lifecycle to K3d. The shared VM has four vCPUs and 8 GiB RAM.
We want to practise scheduling, pod networking and recovery within that budget.

## Decision

Use one `project2027` cluster with one K3s server and two agents. Keep the
server schedulable and retain the bundled platform components. Publish the API
and ingress on loopback through one K3d proxy. Select the lab Docker endpoint
and Kubernetes context explicitly. Use namespaces for ordinary workload
separation and reserve separate clusters for future isolation requirements.

## Alternatives

| Option | Trade-off |
| --- | --- |
| Single node | Uses less memory but cannot demonstrate placement across nodes or cross-node pod traffic. |
| Three servers | Enables embedded etcd quorum exercises, at the cost of two extra control planes. All would still fail together with the VM. |
| Multiple clusters | Provides independent APIs and upgrade paths but duplicates system workloads and increases the chance of targeting the wrong environment. |

## Consequences

Two agents provide distinct scheduling targets. The sole server and its
SQLite store remain single points of failure. The VM is the failure domain
for all nodes. Node-local storage requires separate backups. Revisit this
decision when independent failure domains, control-plane failover or stronger
workload isolation become learning objectives.

See the [cluster architecture](../architecture/kubernetes-cluster.md) and
[operations runbook](../runbooks/k3d.md).
