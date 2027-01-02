# ADR 0008 — Private production readiness reviews

Accepted on 2027-01-02.

## Context

K3d runs the server and agents as Linux containers sharing a VM. A Pod
with host PID and filesystem mounts would expand access while observing a
different process layout from a conventional kubeadm installation.
A Mac binary inspecting its own host would inspect the wrong operating system.

## Decision

Use the [K3s CIS 2.0 self-assessment](https://docs.k3s.io/security/self-assessment-2.0)
for the v1.34–v1.37 line. Recheck applicability at each Kubernetes upgrade.
The [kube-bench v0.17.0 release](https://github.com/aquasecurity/kube-bench/releases/tag/v0.17.0)
has a Linux ARM64 archive. Its [configuration](https://github.com/aquasecurity/kube-bench/blob/v0.17.0/cfg/config.yaml)
has no K3s 2.0 mapping for 1.37. The [available profiles](https://github.com/aquasecurity/kube-bench/tree/v0.17.0/cfg)
include older K3s versions and a generic CIS 2.0 profile. Do not silently
substitute another distribution or rewrite the tests. No kube-bench
binary, privileged Job, agent or additional cluster grant is needed.

Use the existing operator session for bounded evidence collection.
The [operator procedure](../runbooks/platform-security.md#private-production-readiness-review)
separates live findings from public validation. Keep a row for every
numbered control in this K3s guide, including manual reviews and architectural
exclusions. The guide assumes embedded etcd. Require a separate assessment
for SQLite custody and recovery. The guide jumps from section 2 to 4.
Assess audit delivery explicitly alongside its API logging controls.

## Consequences

This is a local crosswalk, without a kube-bench score or CIS certification.
Missing launch history, inherited defaults, process rotation, policy exceptions
and compensating controls require human review. The collection identity
is powerful. Restrict it to the trusted operator, retain findings privately
and keep CI independent of the lab. No unattended promotion or remediation
follows a successful run.
