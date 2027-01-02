# Architecture decisions

Each record explains one significant choice, its alternatives and its
consequences. Number new records in order. When a decision changes, add a
new record and mark the old one as superseded.

| ADR | Decision | Accepted |
| --- | --- | --- |
| [0001](0001-local-platform.md) | Run Docker in a dedicated Colima profile | 2026-12-28 |
| [0002](0002-cluster-topology.md) | One K3d cluster with one server and two agents | 2026-12-28 |
| [0003](0003-infrastructure-automation.md) | Wrap the native tools with Make and Bash | 2026-12-28 |
| [0004](0004-local-gitops.md) | Bootstrap Argo CD with Helm and deliver workloads from Git | 2026-12-30 |
| [0005](0005-vulnerability-scanning.md) | Scan the ARM64 deployment inputs in validation | 2027-01-02 |
| [0006](0006-local-pki.md) | Issue private certificates from a local authority | 2027-01-02 |
| [0007](0007-local-recovery.md) | Keep encrypted recovery sets on the host | 2027-01-02 |
| [0008](0008-private-readiness.md) | Review production readiness privately on the operator Mac | 2027-01-02 |
| [0009](0009-security-events.md) | Separate audit access from runtime capture | 2027-01-02 |
