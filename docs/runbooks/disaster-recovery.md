# Back up and recover project2027

## Recovery safeguards

There is no live restore target. Capture uses read-only SQLite connections
and VM memory. An interrupted capture leaves K3s and the workloads running.
Keep the previous snapshot, inspect the failed phase and retry only after
checking space, access and the repository. A failed init may have created
a Keychain item or a partial directory. Preserve both. Never initialize over
a repository or delete a credential to fix access. Inspect Restic config
presence and the item name without printing the password. Recover from
an independently approved copy when either is damaged. Repository metadata,
K3s state and tokens are confidential. Avoid shell tracing, terminal dumps,
verbose logging and unencrypted exports.

An isolated test authenticates and reads the snapshot in memory and
materializes only SQLite copies in a fresh owner-only directory on the
FileVault Mac. It never targets a running environment. Clean up an
interrupted scratch directory only after authorizing removal and checking
its identity and the host lock. A full reconstruction, any live restore,
shutdown, credential replacement, removal or pruning requires separate
approval and a documented rollback point. To back out of the observability
change revert the Git commit through review. Keep the backup store and keys.

## What survives

Use Git for K3d and Colima configuration, chart pins, RBAC, policies,
Applications, dashboards, rules, issuer and leaf declarations. Record the
commit from the manifest with the incident. Uncommitted changes are outside
the recovery point. The [decision](../decisions/0007-local-recovery.md)
explains the host boundary and why the online approach fits this lab.

| State | Protection and recovery dependency |
| --- | --- |
| K3s v1.37.4+k3s1 on server 0 | SQLite online copy of `/var/lib/rancher/k3s/server/db/state.db`, matched server token from `server/token` and node identities. Agent and node tokens refer to the server token. Preserve versions and name mapping. |
| Sealed Secrets | All controller-labelled TLS key pairs as a portable Kubernetes List, plus the original encrypted archives. Keep historical keys. New keys cannot open old ciphertext. |
| cert-manager | Original AES-GCM signing archive and public trust anchor plus the Kine records. Keep the separate CA Keychain credential. Reissue managed leaves instead of treating them as the authority. |
| Grafana | `monitoring/grafana-data`, 1 GiB, agent 0. Back up grafana.db with its matching secret-key, operator inputs and node TLS pair. Git provides dashboards, providers and pinned image. Reinstall plugins from trusted sources. Generated CSV, image, plugin and cache directories are excluded. |
| Prometheus | 5 GiB on agent 0. Local history is expendable. Admin snapshot API disabled. For new retention requirements plan a supported [TSDB snapshot](https://prometheus.io/docs/prometheus/latest/storage/) or remote write before loss. |
| Loki and Tempo | `logging/storage-loki-0` on agent 1 and `monitoring/storage-tempo-0` on server 0, 5 GiB each. Restore configuration, resume ingestion and accept gaps. WAL, indexes and blocks are excluded. A future consistent export needs coordinated flush, quiescence and independent storage. |
| Alertmanager, Argo CD, Alloy | No additional bound claims. Rebuild the controller StatefulSet, routing and collectors. Redis caches, local silences and per-node Alloy positions can be lost. Check for duplicate or missing deliveries. Recover access using the original private inputs or an approved credential reset. |
| API audit and Falco | The archive excludes the raw server log volume, audit drop-in, policy file and reader positions. Preserve the protected log volume separately. Git contains the policy and configuration. Losing the VM can destroy raw and Loki history together. |

The [K3s restore instructions](https://docs.k3s.io/datastore/backup-restore)
require the matching token. The K3s datastore reported Secret encryption
disabled. Never view SQLite rows in a console. Changed encryption or an
etcd directory blocks this capture. Before enabling encryption add protected
capture of the matching encryption configuration, all required keys and
rotation state, and validate a new recovery point. All three nodes have
separate [registration passwords](https://docs.k3s.io/architecture#how-agent-node-registration-works)
under `/etc/rancher/node/password`, outside the data volume.

Each bound PV is local, RWO, with Delete reclaim policy and hostname
affinity. A claim deletion can discard the underlying directory. The
inventory records actual paths and Docker volume IDs. The path template
is `/var/lib/rancher/k3s/storage/pvc-<claim-uid>_<namespace>_<claim>` inside
the selected node. Map its K3s prefix to that node's anonymous Docker
volume in Colima. Neither log, CNI, kubelet nor shared image-cache mounts
substitute for that volume. A different claim set requires classification
before capture. Do not infer placement on a replacement cluster.

## First setup

Use a trusted Apple Silicon Mac, zsh and the checkout root. Complete
[setup](infrastructure-setup.md), including [TLS](tls.md), the operator
inputs and the sealing controller. The runner uses the existing Python
standard library (tested host 3.15.3, guest 3.12.3 with SQLite 3.45.1),
macOS Security framework, Swift and OpenSSL. No Python packages or guest
installation required. Check available Mac and VM memory and disk first.

```sh
set -eo pipefail
set +x
umask 077
export KUBECONFIG="$HOME/.kube/project2027.yaml"
export DOCKER_CONTEXT=colima-project2027
vault="$HOME/.config/project2027/backups"
test "$(kubectl config current-context)" = k3d-project2027
make status
fdesetup status
df -h "$HOME"
colima ssh --profile project2027 -- sh -c 'free -m && df -h /dev/shm /var/lib/docker'
make install-restic
.local/restic version
make validate-backup
make backup-inventory
```

Expect FileVault on, three Ready nodes, SQLite, four claims, the sealing
key inventory and three volume paths. `make install-restic` downloads
the [Darwin ARM64 release](https://github.com/restic/restic/releases/tag/v0.20.0)
to ignored .local and checks pinned SHA-256 hashes before and after
decompression. Review both hashes on upgrades. Recheck the live mapping
and stop if it differs. Ensure the operator directory and backups are real
directories owned by you, mode 0700. Restore existing material before
considering initialization.

### One-time initialization

Only with fresh approval for this location and credential, and **only for
a new repository**, run the following. Skip on this Mac and on recovery.

```sh
make backup-init CONFIRM=project2027
make backup-list
```

The approved store is `~/.config/project2027/backups/restic-v1` on the Mac,
outside the checkout and VM. The directory name is a local generation.
Restic uses repository format 2. Initialization generates a random 256-bit
credential in the login Keychain, service `project2027-restic-v1`, account
`project2027`. The client receives it through an anonymous file descriptor.
No password in environment, shell history, plist or log. An empty list is
normal only before the first backup. Never move the password into Git or
the repository. Separately escrow the Restic credential and CA credential
with an approved recovery custodian. Use a separately authorized off-device,
versioned or immutable copy of the **complete** repository while quiescent.
Test access independently. Local encryption cannot recover a lost password
or protect against loss of the whole Mac.

## Routine operation

From the same checkout with the lab running and login Keychain unlocked:

```sh
make backup
make backup-list
make backup-status
make backup-verify
make restore-test
make backup-retention
```

The host process locks a private file using flock, including list, check
and restore operations. Do not unlink a lock file to release it. The kernel
releases it on exit. JSON Lines report the phase, time, logical bytes,
newly stored bytes and snapshot ID. No raw subprocess output is relayed.
Success exits zero. The runner exits 3 on lock contention and 1 on other
failures. Make returns nonzero on either. Treat an interrupted command as
incomplete and confirm the repository and latest completed ID before retry.

Capture rechecks Colima, the exact Docker context, kubeconfig and live
mounts. Trusted host access includes root in this one VM. A short-lived
Python process reads both databases through the [SQLite online backup API](https://sqlite.org/backup.html)
and includes committed WAL changes. It checks the standalone copies on
tmpfs and compares the token before and after. The source databases are
opened read-only. No server shutdown or live file copies. The host checks
the key registry for changes and verifies the dedicated CA archive and
Grafana encryption input. Avoid rotations and upgrades during backup.
Inputs are sampled sequentially. Repeat immediately after key rotation,
access changes, migration or major configuration changes.

Restic receives one complete in-memory [stdin backup](https://restic.readthedocs.io/en/stable/040_backup.html)
named project2027.tar with stable host and tag. The manifest records hashes,
lengths, UID, GID, modes, Git commit and storage mapping. Never redirect a
raw dump to a terminal or ordinary file. Allow several times the logical
size in free RAM and sufficient VM tmpfs. Deduplication depends on page
churn. The stored increment is not a measure of logical coverage.

`backup-verify` runs `restic check --read-data` over all packs. For a
specific snapshot use `make restore-test SNAPSHOT="$id"` after selecting
the full ID from the project list. Default is the latest. This works
without a running VM. The test reads the authenticated archive with
`restic dump`, checks the exact member list, regular files, hashes, source
ownership and modes, sealing keys and token. It writes only state.db and
grafana.db to a new 0700 temporary directory in the vault. The Mac copies
must belong to the calling user with mode 0600. They undergo SQLite
integrity checks, live Kine record checks for recovery Secrets and Grafana
user and migration table checks. Only the manifest preserves Linux IDs.
The test never applies a Secret or starts a recovered control plane.

### Schedule and retention

The Mac LaunchAgent is **disabled by default**. Preview for a chosen local
hour (integer 0–23, default 03:00) without installing anything.

```sh
make -s backup-schedule BACKUP_HOUR=3 | plutil -lint -
```

Only after scheduling approval, verify the absolute checkout path, trusted
PATH, Desktop privacy access and Keychain access in that login session.
Do not grant broad permissions to work around a denial. When authorized,
create a new job without overwriting an existing one:

```sh
job="$HOME/Library/LaunchAgents/dev.project2027.backup.plist"
mkdir -p "$HOME/Library/LaunchAgents"
( set -C; make -s backup-schedule BACKUP_HOUR=3 > "$job" )
plutil -lint "$job"
launchctl bootstrap "gui/$(id -u)" "$job"
launchctl print "gui/$(id -u)/dev.project2027.backup"
```

Check `$vault/scheduled.jsonl` and `make backup-status` after the next
run. The schedule does not start Colima. Sleep, logout, a locked Keychain
or unavailable lab can delay or prevent capture. To disable an installed
job use `launchctl bootout "gui/$(id -u)" "$job"` when idle and move its
plist out of LaunchAgents. Do not delete backups.

`make backup-retention` is always a [dry run](https://restic.readthedocs.io/en/stable/060_forget.html)
for seven daily, four weekly and three monthly points. Periods with data
can overlap. Additional snapshots may be kept by Restic. No automatic
forget, prune or cleanup is installed. Review capacity, legal holds,
independent copies and restoration evidence before any separate removal
approval. Keep the original operator, sealing and CA archives.

## Diagnosis

The host writes numeric status atomically to `$vault/status.json` and
publishes a copy as `/var/lib/project2027-backup/backup.prom` inside server
0. The existing node-exporter [textfile collector](https://github.com/prometheus/node_exporter#textfile-collector)
reads through its read-only root mount. No backup content, volume IDs,
passwords, new listeners or additional Kubernetes permissions are needed.
Each agent has an empty directory so the collector can scan it without errors. If Colima is offline the Mac status
file remains authoritative. Run `make backup-status` after startup to
republish. These are observations at operation time, never a continuous
check of the disk. Prometheus itself cannot alert during complete VM loss.

Open **Platform overview → Recovery**. Confirm one series per metric and
the latest values in Grafana Explore with the Prometheus source:

```promql
time() - project2027_backup_last_probe_timestamp_seconds
time() - project2027_backup_last_success_timestamp_seconds
project2027_backup_duration_seconds
project2027_backup_size_bytes
project2027_backup_failures_total
project2027_backup_repository_available
time() - project2027_backup_last_restore_test_timestamp_seconds
```

| Symptom | Check and recover |
| --- | --- |
| ProjectBackupFailed | Check the last JSON event, Keychain, `df -h "$HOME"`, `make status`, `make ca-verify` and `make backup-inventory`. A failed full check requires another successful full check. A failed capture requires a fresh successful backup. Probe again and check the alert clears. |
| ProjectBackupOverdue | No success for 36 hours or missing series. Check the latest ID, host power, login, job status and `make monitoring-targets`. Run a new backup, then compare the timestamp. The warning remains useful with manual scheduling. |
| ProjectRestoreTestOverdue | Missing or failed test, or last success older than 31 days. Run `make backup-verify`, then test a specific healthy snapshot. Preserve failures for investigation. |
| Busy or inaccessible repository | Wait for the owning process. Check path, owner, space, configuration and Keychain. Never force unlock a possible live writer. Quarantine damaged media before attempting recovery. |
| Host status current, dashboard empty | Check `docker --context colima-project2027 exec k3d-project2027-server-0 ls -l /var/lib/project2027-backup/backup.prom`, the rendered collector flag, `node_textfile_scrape_error` and the server target. Refresh and allow two scrapes. |

## Recovery decisions

Daily scheduling targets **RPO 24 hours** for the databases. While
disabled, actual exposure is time since the latest verified capture.
Take a new backup after every critical key change. Git recovery ends at
the last reviewed commit. No telemetry history RPO is promised. Planning
targets on an available host are 30 minutes for Git repair, two hours for
a database or key incident and four hours for a full rebuild. These are
unmeasured objectives. A Mac loss without an independent copy has no
bounded recovery time. Record start, selected point, accepted loss,
validation, actual downtime and decision to reopen service.

### Stage recovery material only after separate approval

1. Record affected nodes, versions, volume mapping and last healthy revision.
   Preserve failed media and current data as rollback evidence. Pause
   competing writers and GitOps synchronization only with approval. Quarantine
   a replacement network before bringing back controllers that can act on Git.
2. Select a full snapshot ID from `make backup-list`. Verify the repository
   and run `make restore-test SNAPSHOT="$id"`. Use format 2 for node identities.
   Require the CLI exit status and both database checks. Stop on any failure.
3. For actual recovery only, use an independently approved encrypted mount,
   private and empty, separate from Git, the working cluster and the backup
   repository. Confirm the mount with `diskutil info "$stage"`. Restrict access
   to the recovery operator. On an isolated recovery host with the matching
   repository and the same pinned binary, Restic can prompt interactively
   for the escrowed password. Never enter it in a command. The following
   stages a verified archive with the handler output going directly into tar.
   Do not run it for a routine test.

```sh
(
  set -eo pipefail
  test -n "$stage"
  test -d "$stage"
  test ! -L "$stage"
  mount | grep -Fq " on $stage "
  test -z "$(ls -A "$stage")"
  test -n "$id"
  make restore-test SNAPSHOT="$id"
  .local/restic -r "$vault/restic-v1" dump "$id" /project2027.tar |
    tar -xf - -C "$stage" --no-same-owner --no-same-permissions
)
```

Use the inventory and checksums in manifest.json before transferring files.
The Linux UID/GID and mode fields are authoritative for the destination.
Restrict the restored database to the minimum required access. Do not apply
Mac UIDs to Linux. Preserve matching CA, operator files and credentials
together. Close the mount after recovery. Revoke access if compromise is
suspected. Never put staging material into a pull request.

### Choose the smallest recovery

- **Deleted resource or bad Git change.** Identify its owner and audit the
  diff and affected PVCs. Revert bad desired state through review. For
  missing objects use the owning Application's existing sync policy or a
  reviewed manual sync without pruning. Restore operator resources through
  their original bootstrap owner. Check events, readiness and drift.
  Never rewind the entire datastore for a stateless Deployment.
- **Control-plane loss.** With a separately approved outage, isolate and
  stop all K3s writers. Preserve the entire original data volume and server
  directory before changes. Use matching K3s, original flags and topology.
  In offline replacement storage restore state.db to a clean
  `/var/lib/rancher/k3s/server/db/` with no unrelated WAL, SHM or journal.
  Restore `token` to `/var/lib/rancher/k3s/server/token` as root, mode 0600.
  Confirm aliases, node passwords and encryption state. Stage each node's
  password at its original path on the corresponding node as root 0600.
  Pre-stage needed PV data before workloads can start. For a snapshot
  with the pilot, also restore the matching [audit policy and drop-in](security-events.md)
  from the reviewed revision, the persistent server log mount and the
  root-owned 0700 audit directory before starting K3s. A restored API
  database may already contain the DaemonSets and manual Application.
  Check their identity and socket access before returning nodes to service.
  Start server before
  agents, check API readiness, node registration and the original Secret
  inventory. Do not run etcd restore commands. If bootstrap or identity
  fails stop, keep the failed replacement isolated and revert to preserved
  volumes as a matched set. A datastore rewind can diverge from newer PVs.
- **Grafana or PV loss.** Identify the real bound node and local.path.
  Protect existing directories before any change. Do not delete a claim.
  With approval quiesce Grafana through its GitOps owner and wait for all
  writers to exit. For a new claim honor WaitForFirstConsumer and placement
  before data import. Stage into a clean replacement directory, preserve
  original file and journals together for rollback and restore only
  grafana.db as 472:472, mode 0660, with its original secret-key. Never
  overlay WAL files. Restore desired replicas via Git. Verify database
  health, login and all three data sources. On failure stop the writer and
  revert database, encryption key and deployment together. For an optional
  telemetry claim confirm accepted history loss, then use the owning
  application's empty-store bootstrap and verify new samples, logs or traces.
- **Sealing key loss.** Suspend sync of dependent ciphertext and quiesce
  the controller before introducing restored keys. Use keys.json from the
  selected set with the [key-registry restore procedure](sealed-secrets.md#back-up-and-restore-the-key-registry).
  Preserve every historical key and avoid overwriting a different registry.
  Validate the committed ciphertext against the restored controller, then
  verify reconciliation and authenticated requests.
- **CA loss.** Restore the public anchor and the original encrypted archive
  to their [documented locations](tls.md#signing-authority-and-leaves).
  Verify the independent CA Keychain credential, run `make ca-verify` and
  follow [CA recovery](tls.md#recovery). Treat unknown key custody as a
  compromise. Never replace the root to silence an alert.
- **Colima loss or clean reconstruction.** Preserve access to the host
  repository and credentials first. Recreate the pinned runtime outside
  the failed storage only with explicit authorization. Choose either the
  matched control-plane procedure above or a clean Git rebuild. Never
  blend independent cluster states. For a clean rebuild on the same Mac use the
  [command sequence](shutdown-and-rebuild.md#part-b-delete-everything-and-rebuild).
  Otherwise follow [setup](infrastructure-setup.md) and [operator recovery](sealed-secrets.md#protect-the-operator-files).
  Restore private files before generating anything. Bootstrap Argo CD,
  namespaces and RBAC, CRDs, key registries, issuer and leaf certificates
  in dependency order. Restore Grafana before resuming monitoring writes,
  then logging and tracing. Restore the [opt-in security components](security-events.md)
  after a verified backup and separate approval. Preserve manual sync boundaries and review
  every Application. A clean rebuild can lose non-Git resources, access
  history and dynamic state.
- **Repository loss.** Stop jobs, retain the damaged copy, recover all
  repository files and their layout from the independent copy to an
  approved clean location. Recover the matching Keychain item separately.
  Check the repository identity, list, verify all packs and test restoration
  before resuming backups. Never repair the only copy in place. Without
  the password or any valid key, encrypted data cannot be recovered.
  Rebuild from Git and independently protected originals where possible.

### Validate before reopening

```sh
make status
kubectl get nodes
kubectl get pv,pvc -A
kubectl -n argocd get applications
make argocd-verify
make sealed-secrets-status
make verify-https
make monitoring-targets
make logging-status
make tracing-status
make rbac-audit
```

Expect three Ready nodes, four bound claims on the intended nodes,
correct SNI, working logins and fresh logs and traces. The pre-pilot
baseline has eight healthy synced Applications and 30 scrape targets.
If recovering the pilot require **nine Applications and 32 targets**.
Verify `make security-status` and rerun the
[private readiness review](platform-security.md#private-production-readiness-review).
Check `make monitoring-alerts` and
`make backup-status`, then capture and test a new point. Work from a
dedicated terminal. Closing it restores the original shell selections.

## Verification record

On 2 January 2027 a live initial capture took 9.87 seconds. A second
capture with node credentials took 9.85 seconds. Restic reported
44,083,200 logical bytes and 7,968,365 newly packed bytes for the second
set. Full pack reads succeeded. An isolated format 2 restore verified 20
members including two independent databases, key metadata and hashes,
then removed its private directory. The retention preview kept both sets.
No live restoration, cold stop, destructive recovery, scheduled execution
or independent media recovery was tested. Full cluster recoverability remains unverified.
