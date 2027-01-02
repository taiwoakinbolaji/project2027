# ADR 0007 — Host-managed recovery sets

Accepted on 2027-01-02.

## Decision

Use Restic 0.20.0 on the approved FileVault Mac. Keep one encrypted
repository outside Git and the Colima VM. Start with manual captures and
preview retention. Scheduling and deletion are separate decisions. Keep
Git authoritative for declarative resources. Use the [recovery runbook](../runbooks/disaster-recovery.md)
for capture, testing, access and failure procedures.

## Evidence and alternatives

The only K3s server uses SQLite in WAL mode. Its token is required to recover
bootstrap records. The Grafana PVC also holds SQLite. VM Python can take
consistent online copies through SQLite's backup API. A live raw copy can
miss committed WAL pages. Cold copies would require downtime. An etcd
snapshot cannot capture this datastore. Docker volumes and all four
local-path claims share one VM disk. There is no independent CSI snapshot
store. In-cluster storage on that disk would share its failure domain.
Velero and a new object store are unnecessary for this scope.

## Consequences

A stable uncompressed tar stream preserves Linux metadata and lets Restic
deduplicate content. The producer must finish successfully before Restic
sees any input. This deliberately trades memory for fail-closed capture
and avoids a plaintext archive on disk. Recheck memory as databases grow.
An individual database has a transaction boundary. The whole lab has no
global transaction. Historical telemetry can be lost. Recovery depends on
the Mac, separately recoverable credentials and a trusted host administrator.
A local attacker with write access could delete snapshots. An independently
controlled copy and a timed full recovery exercise remain necessary.
