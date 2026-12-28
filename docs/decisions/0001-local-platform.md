# ADR 0001 — Use a dedicated Colima profile and k3d

Accepted on 2026-12-28. [ADR 0002](0002-cluster-topology.md) defines the cluster.

## Context

The lab shares a 16 GB Apple Silicon Mac with Docker Desktop and an existing
Colima profile. We need to practise rebuilding a Kubernetes cluster without
reconfiguring the user's other Docker workloads. The lab also needs a clear
boundary between provisioning the Docker host and managing Kubernetes.

## Decision

Use Colima 0.10.3 to run a native ARM64 Linux VM with Docker in a profile
named `project2027`. Keep automatic context activation off and explicitly
target `colima-project2027`. Store the [VM settings](../../infrastructure/local/colima.yaml)
in Git and copy them once to a new profile directory.

Use [k3d](https://k3d.io/stable/) to run K3s nodes as Docker containers.
Disable Colima's built-in Kubernetes. This lets the cluster
be replaced independently of the VM and avoids running two control planes.

## Alternatives considered

| Alternative | Trade-off |
| --- | --- |
| Use Docker Desktop's existing engine | Avoids another VM, but lab images, volumes and cleanup operations would share the everyday Docker daemon. |
| Reuse Colima's default profile | Saves disk space, but changing its resource limits and runtime would affect other work. |
| Enable Colima's built-in K3s | Simplifies initial startup, but ties the cluster to the VM and bypasses the intended k3d node lifecycle. |

## Consequences

The lab has its own daemon, Docker objects and stop/start lifecycle. Operators
must verify the target context before running commands. Separate VMs still
share host RAM, disk space, forwarded ports and any configured host mounts.
Monitor macOS memory pressure and stop the lab when idle. This lab can test
Kubernetes operations locally. EKS identity, networking and managed control
plane behaviour require separate validation.

The [Colima runbook](../runbooks/colima.md) covers safe
setup, resource checks and returning to the previous environment.
