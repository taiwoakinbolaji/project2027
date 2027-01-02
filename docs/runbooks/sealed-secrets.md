# Sealed Secrets

This runbook is independent of the disposable labs. Start at the checkout
root on macOS in a fresh zsh session with the [base tools and cluster](infrastructure-setup.md),
Argo CD and the monitoring namespace. Use the reviewed main revision for bootstrap.
The [shared helpers](../../scripts/lab-shell.sh) define `sealed` for the controller
namespace alongside `lab`, `argo` and `mon`.

```sh
set -o pipefail
set +x
umask 077
source scripts/lab-shell.sh
make status
lab config current-context
lab get namespace argocd monitoring
make validate-secrets
```

Require the dedicated VM, three Ready nodes, k3d-project2027, both namespaces
Active and successful offline checks. The controller checks monitoring at
startup and skips a missing namespace. Create it through the existing monitoring
bootstrap first. Review [ownership](../decisions/0004-local-gitops.md) and the
[recovery procedure](#recover-sealing-keys) before continuing.

## Bootstrap the controller

The operator installs the cluster-scoped CRD separately. The Application
uses the same version with skipCrds. Do not run a second Helm release.
Inspect existing names and stop on foreign objects or unexpected drift.

```sh
lab get crd sealedsecrets.bitnami.com --ignore-not-found
lab get ns sealed-secrets --ignore-not-found
argo get appproject,application | grep sealed-secrets
docker --context colima-project2027 exec k3d-project2027-server-0 ip -4 addr show flannel.1
```

Expect no existing names on first install. Confirm the server Flannel IP
matches the single /32 in namespace.yaml. Review and change that rule first
if different. Never allow the entire Pod CIDR.

```sh
make -s sealed-secrets-crd | lab apply --server-side --field-manager=project2027-crds -f -
lab wait --for=condition=Established crd/sealedsecrets.bitnami.com --timeout=60s
lab apply -f environments/local/sealed-secrets/namespace.yaml
lab apply -f environments/local/sealed-secrets/access.yaml
argo apply -f environments/local/projects/sealed-secrets.yaml
```

A fresh installation has no matches before apply. Expect the CRD Established,
the restricted namespace, internal ingress policy, identity, scoped grants and
AppProject created. On a rebuild restore keys **here**, before registering
the controller or syncing consumers. For an upgrade review the CRD diff
first, back up keys, apply compatible schema additions before the workload
and keep existing keys and CRDs through rollback.

```sh
lab patch --local -f environments/local/applications/sealed-secrets.yaml --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":null}}}' -o yaml | argo create --save-config -f -
argo get application sealed-secrets -o json |
  jq '{sync:.status.sync.status,resources:[.status.resources[]?|[.kind,.name,.requiresPruning]]}'
```

Wait for comparison. Review the diff in Argo CD. Expect one Deployment and
two ClusterIP Services, no deletions and no shared resources. After review,
apply the approved auto-sync and self-healing policy on main. Pruning and
cascading deletion stay disabled. Skip create on existing installations.

```sh
argo apply -f environments/local/applications/sealed-secrets.yaml
sealed rollout status deployment/sealed-secrets --timeout=180s
make sealed-secrets-status
```

Wait for creation before checking rollout. Require Synced, Healthy and a ready
replica. An empty encrypted credential inventory is expected before adoption.
If the rollout fails, check pod readiness and warning reasons. Revert the
chart, digest and values together by reviewed PR and resync. Never delete the
namespace, CRD, keys or a consumer Secret to fix sync. Pause dependent changes
during an outage. Existing Secrets can still serve workloads.

## Recover sealing keys

A new cluster creates a different key. Without the original keys, old ciphertext
cannot be recovered from Git. See [encrypted export and restoration](#back-up-and-restore-the-key-registry).
Stop before syncing consumers. Restore a verified
encrypted backup only to the approved replacement cluster. If unavailable,
recover credentials from their independent protected sources and reseal after
approval. Never replace a live key, delete old keys or assume a successful
controller rollout proves disaster recovery.

## Install kubeseal and authenticate the certificate

Use [kubeseal 0.41.2](https://github.com/bitnami/sealed-secrets/releases/tag/v0.41.2)
to match controller 0.41.2 in chart 2.22.0. The pinned multi-platform image
includes linux/arm64. Check for an existing client before installing on M3.
Keep one copy on PATH. The download directory contains only public software.

```sh
type -a kubeseal
```

Only if missing, verify the Darwin ARM64 archive before installing it.
Stop at the first error. Add `$HOME/.local/bin` to your shell PATH once.

```sh
(
  set -e
  test "$(uname -sm)" = "Darwin arm64"
  tools=$(mktemp -d)
  curl -fsSL --retry 3 -o "$tools/cli.tgz" \
    https://github.com/bitnami/sealed-secrets/releases/download/v0.41.2/kubeseal-0.41.2-darwin-arm64.tar.gz
  echo "4f9ce57bb69c419f1a94e88e0d2d5755b395f7926e34d99bf91bc8e084e27ae4  $tools/cli.tgz" | shasum -a 256 -c -
  tar -xzf "$tools/cli.tgz" -C "$tools" kubeseal
  mkdir -p "$HOME/.local/bin"
  test ! -e "$HOME/.local/bin/kubeseal"
  install -m 0755 "$tools/kubeseal" "$HOME/.local/bin/kubeseal"
)
export PATH="$HOME/.local/bin:$PATH"
kubeseal --version
seal() {
  kubeseal --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 \
    --controller-namespace=sealed-secrets --controller-name=sealed-secrets "$@"
}
work=$(mktemp -d)
seal --fetch-cert > "$work/public.pem"
openssl x509 -in "$work/public.pem" -noout -dates -fingerprint -sha256
```

Expect archive OK, matching version and a currently valid certificate.
The authenticated Kubernetes Service proxy is the trust path. Verify the
fingerprint with a trusted operator on change. A substituted public key can
divert credentials. Never disable TLS verification or accept an arbitrary URL.
Refresh before sealing, especially after renewal or rebuilding.

## Scope and safe inputs

Strict binds each encrypted value to namespace **and** name. Namespace-wide
permits renaming inside the same namespace. Cluster-wide permits replay
anywhere the controller has rights. Neither broader mode is permitted here.
Data key names and metadata remain visible. Keep them free of private details.
This check generates disposable randomness only in memory. It creates no API
objects. Never print the pipeline or enable shell tracing.

```sh
openssl rand -hex 32 |
  mon create secret generic scope-check --from-file=probe=/dev/stdin --dry-run=client -o json |
  seal --scope strict --cert "$work/public.pem" > "$work/probe.json"
seal --validate < "$work/probe.json"
jq '.metadata.name="different"' "$work/probe.json" | seal --validate
jq '.metadata.namespace="default"' "$work/probe.json" | seal --validate
```

Require success for the original and decryption rejection for **each** change.
A proxy timeout or 403 proves nothing about scope. Do not apply this probe.
For approved new credentials use a protected input stream or a silent prompt
in a short-lived subshell. In zsh, `read -rs 'value?Credential: '` followed
by the shell builtin `printf %s "$value"` piped directly to the client-side
`--from-file=KEY=/dev/stdin` step keeps input out of history and process
arguments. Reject empty input, keep xtrace off and unset the variable on exit.
Avoid exported variables, literals, debug logs, plaintext temp files, clipboard
history and verbose HTTP tracing. Mounted files need restrictive permissions
and a reload strategy. Environment values can leak to children and crash dumps,
and require replacement Pods to refresh. A subPath mount also misses updates.
Neither transport protects against an authorised reader or compromised process.

## Adopting metrics authentication

Only monitoring/metrics-auth qualifies for in-place migration. Require approval,
a verified sealing-key backup, the matching private monitoring files, a working
TLS login and a Secret with no other owners. Record its UID. Stop on a mismatch.
The monitoring Application owns only the SealedSecret, wave -2 before the
Traefik middleware at -1. Protect both from pruning. The controller can get
and update this one pre-seeded Opaque Secret. This avoids namespace-wide
create permission, which Kubernetes cannot restrict by resource name.
`skipRecreate` disables the plaintext watch. Deletion or out-of-band changes
require manual investigation even if Argo CD reports Synced.

Before merging an adoption, record the Helm revision, ensure the restricted
controller is healthy and validate the candidate. Review the change to
[discovery](../../bootstrap/argocd/values.yaml) and the existing monitoring
writer. Argo CD rolls when its configuration changes. Keep application sync
paused during recovery if permissions or dependencies are missing.

```sh
helm --kubeconfig "$HOME/.kube/project2027.yaml" --kube-context k3d-project2027 -n argocd list
make sealed-secrets-status
make validate-argocd validate-monitoring
make argocd-upgrade
make argocd-status
lab apply -f environments/local/sealed-secrets/access.yaml
lab apply -f environments/local/monitoring/access.yaml
argo apply -f environments/local/projects/monitoring.yaml
```

Expect all active Argo CD components Ready and existing Applications Healthy.
If an upgrade fails, inspect rollout status. With approval and no consumers
depending on the new discovery rules, use the recorded good revision with
`helm --kubeconfig "$HOME/.kube/project2027.yaml" --kube-context k3d-project2027 -n argocd rollback argocd "$revision" --wait`.
Reapply the corresponding reviewed grants and project, then repeat status.
Never remove discovery for an active consumer. Restore Alloy by reverting
only the reviewed collector change and verify `make logging-status`.

For adoption use the operator's protected file. This comparison reads the
API response in memory and returns only a boolean. Never inspect raw JSON.

```sh
private="$HOME/.config/project2027/monitoring"
file=observability/prometheus/resources/metrics-auth.yaml
mon get secret metrics-auth -o json | jq -e --rawfile users "$private/users" '
  .type=="Opaque" and .data=={users:($users|@base64)} and
  (.metadata.ownerReferences|length)==0 and (.immutable!=true)'
mon get secret metrics-auth -o custom-columns='UID:.metadata.uid,TYPE:.type'
seal --validate < "$file"
mon apply --dry-run=server --validate=strict -f "$file" -o name
```

Expect true, the same UID before and after, a successful validation and
one SealedSecret name. Confirm no foreign labels, annotations or writers.
Only for a reviewed adoption of the original object, opt in just before
the approved merge. Do not use this to take over a foreign Secret.

```sh
mon annotate secret metrics-auth sealedsecrets.bitnami.com/managed=true \
  sealedsecrets.bitnami.com/skip-set-owner-references=true
```

On a rebuild `make monitoring-init` seeds a missing object with these flags.
After merging, wait for the monitoring Application to observe main and check
both asynchronous reconciliation and actual login. Never manually apply the
encrypted object as a second writer.

```sh
mon wait --for=condition=Synced sealedsecret/metrics-auth --timeout=180s
make sealed-secrets-status
mon get secret metrics-auth -o json |
  jq '{uid:.metadata.uid,type,keys:(.data|keys),owners:(.metadata.ownerReferences|length)}'
for host in prometheus alertmanager; do
  curl -q --noproxy '*' --cacert "$HOME/.config/project2027/project2027-ca.crt" -sS -o /dev/null \
    -w '%{http_code}\n' "https://$host.localhost:8443/-/ready"
  curl -q --noproxy '*' --cacert "$HOME/.config/project2027/project2027-ca.crt" --netrc-file "$private/netrc" \
    -fsS -o /dev/null -w '%{http_code}\n' "https://$host.localhost:8443/-/ready"
done
```

Expect current generation Synced, same UID, Opaque, only `users`, zero owners
and 401 then 200 per host. Argo CD protects the encrypted resource against
pruning and deletion. The template omits a controlling owner reference so
garbage collection will not cascade from a deleted SealedSecret. Direct
deletion or namespace loss still removes the usable Secret.

## Reseal or rotate

For a new independent lab use a separate protected fork and matching
Application sources. Generate private inputs with `make monitoring-init`
only on that fresh target, before monitoring is registered. For a rebuild
of this lab restore matching inputs and keys instead. Reuse the checked-in
identity and protections. Change only the encrypted field, never copy live
object annotations into Git.

```sh
file=observability/prometheus/resources/metrics-auth.yaml
private="$HOME/.config/project2027/monitoring"
seal --fetch-cert > "$work/public.pem"
openssl x509 -in "$work/public.pem" -noout -fingerprint -sha256 -dates
```

After checking the certificate, create a candidate from the matching verifier.

```sh
(
  set -e
  mon create secret generic metrics-auth --dry-run=client --from-file=users="$private/users" -o json |
    seal --cert "$work/public.pem" --scope strict --format json |
    ruby -rjson -ryaml -e '
      obj = YAML.safe_load(File.read(ARGV.first))
      obj.fetch("spec")["encryptedData"] = JSON.parse(STDIN.read).fetch("spec").fetch("encryptedData")
      puts obj.to_yaml' "$file" > "$work/candidate.yaml"
  seal --validate < "$work/candidate.yaml"
  mon apply --dry-run=server -f "$work/candidate.yaml" -o name
  cp "$work/candidate.yaml" "$file"
  make validate
)
```

Review the encrypted change via PR. Resealing preserves the login. For an
approved password rotation separately stage a new high-entropy password
in a protected credential store, regenerate the bcrypt file with
`htpasswd -niB -C 10 observer` reading the password on stdin, and update
only the corresponding client entries in the private netrc at cutover.
Retain the previous encrypted revision and matching private files until
login succeeds. A verifier cannot restore a lost password. After compromise
rotate the application credential too, since an old private key can still
decrypt historical Git revisions.

If a new revision fails, pause automatic [monitoring sync](argocd.md#pause-and-resume)
for **monitoring** and review the condition and events without messages. Restore
the last working ciphertext by PR and matching protected client files. Resume
only after reviewing the diff. If the handover was aborted before any encrypted
resource existed, remove only the two opt-in flags after verifying the original
UID and data. Never strip them from an active target.

```sh
mon annotate secret metrics-auth sealedsecrets.bitnami.com/managed- \
  sealedsecrets.bitnami.com/skip-set-owner-references-
```

For a missing target restore the approved original files and use
`make monitoring-init` after checking all its other prerequisites. Confirm
the controller reconciles on a reviewed encrypted revision change. Recheck
status, UID where preserved and both authenticated routes.

## Back up and restore the key registry

The private registry is in the controller namespace. Its public certificate
encrypts inputs. The private RSA keys decrypt the envelope keys. Renewal every
720h adds a new key. Older ciphertext still requires its historical keys.
Back up all active keys after installation, every renewal and before upgrades
or deletion. Keep prior archives, including keys retired from active use.
Never export to a shell variable, Git, a CI artifact or an unencrypted file.

The approved local destination is an AES-256 encrypted macOS disk image in
`~/.config/project2027/backups`. Its passphrase is separate in the login
Keychain under the image filename, account `project2027`. Restrict access
to the recovery operator. An unlocked volume exposes its contents to that
identity. Use only a trusted Mac. Keep an independently approved off-device
encrypted copy and separately escrow its unlock credential before relying
on this for host loss.

Manual export only, after confirming `lab`, `sealed` and `seal` above. Use a fresh
image with an independently generated high-entropy password through the
macOS secure prompt, never a command argument. Save it in Keychain. Stop
on any failure. Confirm the image reports encrypted and the mount is the
new volume before writing. Never reuse an existing filename.

```sh
umask 077
vault="$HOME/.config/project2027/backups"
mkdir -p "$vault"
chmod 700 "$vault"
image="$vault/sealed-secrets-backup-$(date -u +%Y%m%dT%H%M%SZ).dmg"
mnt=$(mktemp -d)
mnt=$(cd "$mnt" && pwd -P)
hdiutil create -size 32m -fs HFS+ -volname SealingKeys -encryption AES-256 "$image"
chmod 600 "$image"
hdiutil isencrypted "$image"
hdiutil attach -nobrowse -owners on -mountpoint "$mnt" "$image"
mount | grep -F " on $mnt "
```

Run the following once on that encrypted mount. It preserves identity,
type and key labels and strips server bookkeeping. Require nonzero count.
Key values flow only to the encrypted volume. The subshell detaches on exit.

```sh
(
  set -e -o pipefail
  mount | grep -Fq " on $mnt "
  trap 'hdiutil detach "$mnt"' EXIT
  chmod 700 "$mnt"
  test ! -e "$mnt/keys.json"
  sealed get secrets -l sealedsecrets.bitnami.com/sealed-secrets-key=active -o json |
    jq -ceS 'select((.items|length)>0 and all(.items[]; .type=="kubernetes.io/tls" and
      .metadata.namespace=="sealed-secrets" and (.data|keys)==["tls.crt","tls.key"])) |
      {apiVersion:"v1",kind:"List",items:[.items[]|{apiVersion:"v1",kind:"Secret",
      type,data,metadata:(.metadata|{name,namespace,labels})}]|sort_by(.metadata.name)}' > "$mnt/keys.json"
  chmod 600 "$mnt/keys.json"
  jq '.items|length' "$mnt/keys.json"
)
```

Reopen read-only. Use the disposable scope challenge from the same certificate
only. The recovery check consumes output privately and prints no payload.
Success proves the current key works offline. Revalidate historical
ciphertexts against a recovered controller before declaring a rebuild usable.

```sh
hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
seal --recovery-unseal --recovery-private-key="$mnt/keys.json" < "$work/probe.json" |
  jq -e '.metadata.name=="scope-check" and (.data.probe|length)>0' >/dev/null
hdiutil detach "$mnt"
```

**Restore only with approval on an empty replacement registry.** Select the
verified archive, check the context again and review names only. Do not use
apply, force or replace. Stop on collisions. If the controller was already
started, preserve its new keys and get approval for a controlled reload.

```sh
lab config current-context
sealed get secrets -l sealedsecrets.bitnami.com/sealed-secrets-key=active -o name
hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
jq -e '(.items|length)>0 and all(.items[]; .kind=="Secret" and
  .metadata.namespace=="sealed-secrets" and .type=="kubernetes.io/tls" and
  .metadata.labels["sealedsecrets.bitnami.com/sealed-secrets-key"]=="active")' "$mnt/keys.json"
sealed create --dry-run=server -f "$mnt/keys.json" -o name
sealed create -f "$mnt/keys.json" -o name
hdiutil detach "$mnt"
```

Require true, expected key names only and successful detach. Start the
controller through Argo CD. External key watching is off. If already running,
after approval use `sealed rollout restart deployment/sealed-secrets` then
`sealed rollout status deployment/sealed-secrets`. Confirm the existing Git file
with `seal --validate < observability/prometheus/resources/metrics-auth.yaml`
before registering monitoring. A different newest public certificate is
possible after renewal. On failure stop, preserve keys and inspect the backup
date and strict identity. Never blindly reissue a login.

## Inventory and diagnose

```sh
lab get secrets -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,TYPE:.type,OWNER:.metadata.ownerReferences[0].kind'
make rbac-audit
```

A missing owner reference alone does not establish ownership. Review managers
and consumers. On the complete platform check the [verified access matrix](platform-security.md#workload-identity-audit).
During bootstrap use the [two focused reviews](platform-security.md#verify-decisions-and-investigate-risk)
after the access files are installed. Keep user workloads out of the key namespace.

| Input and keys | Current owner and migration decision |
| --- | --- |
| monitoring/metrics-auth, Opaque, users | Operator seeds the object. Sealed Secrets maintains the Traefik bcrypt verifier. No password or middleware reference change. |
| monitoring/grafana-admin, Opaque, admin-user, admin-password, secret-key | Operator and Grafana existingSecret. Database password changes separately. Preserve encryption key and [recovery procedure](monitoring.md#recover-grafana-access). |
| monitoring/alertmanager-routes-*, Opaque, alertmanager.yaml | Operator stages immutable routing by content hash. No live notification credentials. Preserve rollback and Operator-generated configurations. |
| monitoring/monitoring-tls and node-metrics-tls | Operator rollback pair and active node proxy pair. Retain the pinned node certificate. |
| monitoring/*-managed-tls and argocd/argocd-server-tls | [cert-manager leaves](tls.md), with the original Argo CD operator files retained for recovery. |
| cert-manager/project2027-ca and cert-manager-webhook-ca | Separate lab signer and webhook authority. Only the lab CA belongs in project clients. |
| argocd/argocd-secret, argocd-initial-admin-secret and argocd-redis, Opaque | Argo CD bootstrap and runtime use admin.password, admin.passwordMtime, server.secretkey, initial password and Redis auth respectively. Keep with original owners. No private repository credential was required. |
| Helm release records, K3s node identities, generated configs, registry keys, reader-dummy | Preserve controller or lab ownership. Never import tokens or generated credentials. |

```sh
make sealed-secrets-status
sealed top pods
sealed get events --field-selector type=Warning -o custom-columns='REASON:.reason,OBJECT:.involvedObject.name'
mon get sealedsecret metrics-auth -o json |
  jq '{generation:.metadata.generation,observed:.status.observedGeneration,conditions:[.status.conditions[]?|{type,status}]}'
make monitoring-targets
make monitoring-alerts
```

Require one ready replica, matching generations, Synced True, no persistent
warnings and one healthy controller scrape. Requests 25m/64Mi and limits
250m/192Mi share the existing VM. Startup checks TCP, liveness checks /healthz
and readiness checks /readyz. NetworkPolicy admits the server route on 8080
and Prometheus on 8081. No Ingress. In Grafana Explore use Prometheus for
`up{job="monitoring/sealed-secrets"}` (1), and
`sum by (reason) (increase(sealed_secrets_controller_unseal_errors_total[15m]))`
(zero or absent in normal operation). A failed Synced gauge for five minutes
fires SealedSecretReconciliationFailed. Absence of a gauge alone proves
nothing. Use Loki `{namespace="sealed-secrets"}` for event markers only.
A quiet controller may produce no new lines. Never log payloads, attach
credentials to trace attributes or print raw events in diagnostics.

| Symptom | Investigation and recovery |
| --- | --- |
| Certificate 502 despite Ready | Verify the server Flannel source, policy, Service and `sealed get endpointslices`. Reapply reviewed single-host policy and retry. |
| 403 or no comparison | Check proxy permission, CRD, controller grants, Argo CD discovery and monitoring project. Repair the narrow missing grant. |
| Decryption failure | Validate the encrypted file and verify scope, namespace, key history and certificate. Restore missing keys with approval. |
| Secret differs despite Synced | Inspect local file provenance and ownership. The plaintext watch is disabled. Investigate tampering before reapplying an approved sealed revision. |

## Datastore boundary

[Inspect encryption status](platform-security.md#inspect-the-security-boundary) separately.
The single K3s 1.37.4 server uses SQLite and reported encryption disabled.
Enabling encryption requires separate approval and a maintenance window.
Use the [host recovery set](disaster-recovery.md) for an online SQLite
copy, matching server token, node identities and the Grafana database.
Keep separate encrypted key archives and protect any future datastore
encryption keys before changing encryption state.
Verify restoration first. For this version [K3s documents](https://docs.k3s.io/cli/secrets-encrypt)
`k3s secrets-encrypt enable`, persisting `--secrets-encryption` on the server
and restarting it. Plan how to persist that setting in K3d without losing
node-local data. Check the start stage and matching hashes before
`k3s secrets-encrypt rotate-keys` and wait for enabled, reencrypt_finished
and matching hashes. A server restart interrupts the only API. Never discard
a key or reverse flags against partially rewritten data. On failure preserve
evidence and use the matched [backup set](https://docs.k3s.io/datastore/backup-restore).
No datastore change is part of controller installation.

## Verify operator credentials

From the checkout root run `make credentials-status` after the [monitoring
setup](monitoring.md#first-installation), a restore or an approved rotation.
This read-only check uses the dedicated lab, [kubeseal](#install-kubeseal-and-authenticate-the-certificate)
and operator files on this Mac. Use the deployed Git revision. The controller
validates the checked-out ciphertext without exposing the verifier.
The existing `make sealed-secrets-status` remains useful during bootstrap,
before the monitoring Application is registered.

- Require a current Synced condition for metrics-auth, matching bcrypt file,
  managed and non-cascading annotations and no controlling owner. Check both
  Prometheus and Alertmanager for HTTP 401 then 200.
- Require matching Grafana bootstrap credentials and encryption key, a
  consistent private netrc and a live administrator identity. [Grafana's
  encryption key](https://grafana.com/docs/grafana/latest/setup-grafana/configure-grafana/#secret_key)
  protects stored settings. Moving the bootstrap password to Git would leave
  SQLite unchanged because [Grafana initializes the login once](https://grafana.com/docs/grafana/latest/setup-grafana/configure-grafana/#admin_password).
  A second writer would compete with [recovery](monitoring.md#recover-grafana-access).
- Expect two matching operator monitoring pairs and four managed leaves.
  Check the [CA and HTTPS gates](tls.md#diagnosis) separately. Check all node-exporter HTTPS targets. An
  expired certificate, wrong endpoint or missing file requires investigation,
  never an insecure bypass. Restore matching pairs or schedule renewal with
  client trust changes. Keep [Argo CD TLS](argocd.md#renew-the-certificate)
  available before GitOps starts on a replacement cluster.
- Expect the anonymous Argo CD API request to return 401. A bootstrap Secret
  warning concerns its presence only. Verify the replacement login in a fresh
  browser session before any approved cleanup. Follow [sign-in](argocd.md#sign-in).
  Keep signing keys, Redis authentication and admin state with Argo CD.

## Protect the operator files

Store these files separately from the sealing-key archive. This backup covers
operator inputs for monitoring and Argo CD TLS. It excludes the Grafana database,
Argo CD admin login, kubeconfig, signing keys and application volumes.
Use the [registry backup procedure](#back-up-and-restore-the-key-registry)
for sealing keys. Both images require separate unlock credentials. Save each in
Keychain under its image filename and escrow separately before relying on it
for Mac loss. Keep independent encrypted copies on approved offline storage.

On a trusted Mac, use a fresh zsh terminal. Run `make credentials-status`
first. After any credential or certificate change, create a new image using a
new random password through the macOS prompt. Never overwrite an old backup.
Stop if `hdiutil isencrypted` does not report YES.

```sh
umask 077
set +x
base="$HOME/.config/project2027"
mkdir -p "$base/backups"
chmod 700 "$base/backups"
files=(monitoring/{monitoring.crt,monitoring.key,node.crt,node.key,grafana,secret-key,users,metrics,netrc}
       argocd/{argocd.localhost.crt,argocd.localhost.key})
image="$base/backups/operator-inputs-$(date -u +%Y%m%dT%H%M%SZ).dmg"
mnt=$(mktemp -d)
mnt=$(cd "$mnt" && pwd -P)
hdiutil create -size 32m -fs HFS+ -volname OperatorInputs -encryption AES-256 "$image"
chmod 600 "$image"
hdiutil isencrypted "$image"
```

Mount privately, copy only the allowlist, detach, then verify every file
against a fresh read-only mount. Require both detach operations and all
eleven comparisons to succeed. Stop on failure and preserve the last good
archive. If interrupted, check `mount` and detach any remaining mount.

```sh
(
  set -e -o pipefail
  hdiutil attach -nobrowse -owners on -mountpoint "$mnt" "$image"
  trap 'hdiutil detach "$mnt"' EXIT
  mount | grep -Fq " on $mnt "
  chmod 700 "$mnt"
  mkdir -m 700 "$mnt/monitoring" "$mnt/argocd"
  for f in "${files[@]}"; do
    test -f "$base/$f" && test ! -L "$base/$f" || exit 1
    install -m 600 "$base/$f" "$mnt/$f"
  done
  hdiutil detach "$mnt"
  hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
  for f in "${files[@]}"; do cmp -s "$base/$f" "$mnt/$f"; done
  echo "Verified ${#files[@]} files"
)
```

For recovery on a clean Mac only, define `base`, `mnt` and `files` as above.
Set `image` to the verified existing image path. Restore before the [Argo CD
certificate step](argocd.md#set-up-tls-once) and monitoring initialization.
The following refuses existing directories. On partial failure preserve
the recovered files and investigate before resuming.

```sh
(
  set -e
  hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
  trap 'hdiutil detach "$mnt"' EXIT
  mkdir -p -m 700 "$base"
  test ! -L "$base"
  for dir in monitoring argocd; do
    test ! -e "$base/$dir" && test ! -L "$base/$dir" || exit 1
  done
  mkdir -m 700 "$base/monitoring" "$base/argocd"
  for f in "${files[@]}"; do
    test -f "$mnt/$f" && test ! -L "$mnt/$f" || exit 1
    install -m 600 "$mnt/$f" "$base/$f"
    cmp -s "$base/$f" "$mnt/$f"
  done
)
```

Re-establish local certificate trust only after verifying the recovered
certificates. Recheck `make credentials-status` after full bootstrap. Archive
comparison tests file recovery. A replacement-cluster drill is separate.
