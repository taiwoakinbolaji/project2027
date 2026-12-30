# Operate Argo CD locally

Read the [ownership decision](../decisions/0004-local-gitops.md) before
onboarding. Use one macOS zsh terminal at the repository root. Stop on
unexpected output. Nginx tracks protected `main` with
[automated sync](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/).
A merge can update the Deployment, Service, Ingress, ResourceQuota and
LimitRange. Review all five before merging. The controller does not prune
removed objects or continuously repair live drift at the same revision.
The Application, project, RBAC and Helm release are operator-managed.

## Check the target and install

Complete [setup](infrastructure-setup.md) first. Define these helpers in
each new terminal before using `lab`, `argo` or `release`. The
[sign-in instructions](#sign-in) work without them.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
lab() { kubectl --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 "$@"; }
argo() { lab -n argocd "$@"; }
release() { helm --kubeconfig="$HOME/.kube/project2027.yaml" --kube-context k3d-project2027 -n argocd "$@"; }
make preflight
make status
make validate-argocd
release list -A
lab get crd ingressroutetcps.traefik.io
lab get ingressroutetcp -A
lab get ns argocd platform-lab --ignore-not-found
lab get crd applications.argoproj.io appprojects.argoproj.io applicationsets.argoproj.io --ignore-not-found
```

Expect the dedicated engine, three Ready nodes, the pinned CLI, a verified
chart checksum, successful lint and valid GitOps and RBAC resources. The
inventory commands check ownership. Require the Traefik TCP CRD and no
conflicting route for `argocd.localhost`. On first install, investigate any
existing Argo CD namespace, CRDs or release before proceeding. Never
take over a foreign release. The three K3s releases stay under K3s.

```sh
make argocd-install
make argocd-status
```

The [installer](../../scripts/argocd.sh) verifies the dedicated environment,
downloads and verifies the pinned archive and waits up to six minutes.
A deployed release is reused. Check that the controller StatefulSet and
the server, repo server and Redis Deployments each have one Ready replica.
ApplicationSet should read 0/0. A completed Redis setup Job is normal.
Match the names in the status output
to the comments in [the Helm values](../../bootstrap/argocd/values.yaml).
Expect one Helm-owned IngressRouteTCP, an internal Service and no public
dashboard endpoint. For an existing release without the route, install the
certificate below and follow the [upgrade procedure](#upgrade-and-troubleshoot)
once. The URL change can roll the server, repo server and controller.

To trace an Nginx sync, start with the [Application](../../environments/local/applications/nginx.yaml).
Find its branch, path and patch, then follow `repoServer` (render) and
`controller` (compare and apply) in the values file. The dashboard shows
the result through `server`. [Redis caches results](https://argo-cd.readthedocs.io/en/stable/operator-manual/high_availability/).
The [Redis credential job](https://argo-cd.readthedocs.io/en/stable/user-guide/commands/argocd_admin_redis-initial-password/)
runs during Helm operations, independently of Nginx syncs.

## Local dashboard and repository access

For daily use open **[https://argocd.localhost:8443](https://argocd.localhost:8443)**
when the lab is running. No terminal or forward is required. The Mac resolves
`.localhost` locally. The chart's [TCP route](../../bootstrap/argocd/values.yaml)
selects the exact TLS hostname on Traefik's existing `websecure` listener.
Keep the hostname even when testing in a terminal. A request to the IP alone
will not select the route. See [traffic flow](../architecture/kubernetes-cluster.md#argo-cd-over-local-https).

### Set up TLS once

Use the dedicated helpers above. In each new terminal define the paths
and check the host, loopback publication and existing Secret.

```sh
tlsdir="$HOME/.config/project2027/argocd"
cert="$tlsdir/argocd.localhost.crt"
key="$tlsdir/argocd.localhost.key"
dscacheutil -q host -a name argocd.localhost
docker --context colima-project2027 port k3d-project2027-serverlb 443/tcp
argo get secret argocd-server-tls --ignore-not-found -o name
```

Expect loopback addresses only and `127.0.0.1:8443`. No Secret name means
the server uses its default certificate. For an existing Secret verify
ownership before proceeding. If the matching files already exist, reuse
them. Never print the key, add it to Git or include it in Helm values.

On a new Mac generate a one-year server certificate for this hostname only.
This block refuses an existing directory. Keep the two files in protected
local storage for recovery.

```sh
issue_dashboard_cert() (
  set -eu
  umask 077
  mkdir -p "$HOME/.config/project2027"
  mkdir -m 700 "$1"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 365 \
    -subj '/CN=argocd.localhost' -addext 'subjectAltName=DNS:argocd.localhost' \
    -addext 'basicConstraints=critical,CA:FALSE' \
    -addext 'keyUsage=critical,digitalSignature,keyEncipherment' \
    -addext 'extendedKeyUsage=serverAuth' \
    -keyout "$1/argocd.localhost.key" -out "$1/argocd.localhost.crt"
)
issue_dashboard_cert "$tlsdir"
```

Inspect the public fingerprint and expiry. On initial setup or after cluster
loss, create the [Argo CD TLS Secret](https://argo-cd.readthedocs.io/en/stable/operator-manual/tls/)
**only when absent**. Creation does not overwrite an existing Secret.

```sh
openssl x509 -in "$cert" -noout -subject -dates -sha256 -fingerprint
argo create secret tls argocd-server-tls --cert="$cert" --key="$key"
```

The server reloads the pair automatically. If upgrading an older installation,
apply the chart upgrade now. Verify the route before trusting the certificate.

```sh
argo get ingressroutetcp argocd-server -o yaml
curl --noproxy '*' --cacert "$cert" -fsS -o /dev/null -w '%{http_code} %{remote_ip}\n' https://argocd.localhost:8443/
```

Expect TLS passthrough to `argocd-server` port 443 and HTTP 200 on
`127.0.0.1`. Never ignore a certificate warning or sign in through an
unverified endpoint. If you want browser trust, approve this one-time
macOS prompt for the verified public certificate. It targets SSL for
this hostname in your login keychain. No system-wide CA is installed.

```sh
security add-trusted-cert -r trustRoot -p ssl -s argocd.localhost \
  -k "$HOME/Library/Keychains/login.keychain-db" "$cert"
security verify-cert -c "$cert" -p ssl -s argocd.localhost
/usr/bin/curl --noproxy '*' -fsS -o /dev/null -w '%{http_code}\n' https://argocd.localhost:8443/
```

Expect successful verification and HTTP 200 without a CA override. If
approval was cancelled the public certificate may already be present but
untrusted. Run the trust step from an interactive Terminal when ready.
Browsers with separate trust stores may require their own approval.

### Sign in

**First login.** With the cluster running and [TLS verified](#set-up-tls-once),
open [Argo CD](https://argocd.localhost:8443). Run this from any directory
in a fresh macOS Terminal. It selects the dedicated cluster and copies the
initial password to your clipboard without printing it.

```sh
kubectl --kubeconfig="$HOME/.kube/project2027.yaml" \
  --context=k3d-project2027 \
  -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -D | pbcopy
```

No output is expected on success. If you see an error, stop before pasting.
Enter `admin` and press Command-V in the password field. After signing in,
change the password under **User Info**, save it in your password manager
and clear the clipboard with `pbcopy </dev/null`.

**Later logins.** Use the password from your password manager. The Secret
holds only the initial password and may have been removed after rotation.
Never paste credentials into Git, chat or command arguments.

**Password recovery.** For connection errors, run `make status` from the
repository root. A `Forbidden` response means your Kubernetes identity
lacks permission to read the Secret. Ask an authorised operator for help.
If the Secret is missing or the initial password fails, check your password manager.
If the current password is lost, an authorised operator can follow
[Argo CD's admin reset procedure](https://argo-cd.readthedocs.io/en/stable/faq/#i-forgot-the-admin-password-how-do-i-reset-it).
Confirm the dedicated kubeconfig, context and namespace before changing
credentials. Verify the new login and update your password manager.

### Repository access

The public GitHub source uses anonymous read-only HTTPS. No repository
Secret is needed. If it becomes private, apply the project first. In
Settings → Repositories → Connect Repository choose HTTPS, the exact
project URL ending in `.git` and project `project2027`. Enter your GitHub
username and a short-lived fine-grained token restricted to this repository
with Contents read-only. Verify Successful, refresh the app, then revoke
any superseded token. Store credentials only through Argo CD's protected
repository settings. Kubernetes Secrets require restricted RBAC and
appropriate backup protection. Keep TLS verification enabled.

### Dashboard recovery

- **No route or wrong certificate.** Run `make status`, `argo get svc argocd-server`
  and `argo get endpointslices -l kubernetes.io/service-name=argocd-server`.
  Expect ClusterIP port 443 and ready endpoints. Check the exact SNI name,
  TCP route and certificate expiry. A 401 from `/api/v1/applications`
  without credentials is expected. Port 8080 has no dashboard route.
- **Isolate Traefik.** Run `lsof -nP -iTCP:9090 -sTCP:LISTEN` to identify
  conflicts. On a free port run `make argocd-dashboard` and open
  `https://argocd.localhost:9090`. If busy, use
  `make argocd-dashboard ARGOCD_PORT=19090` and the matching URL.
  Ctrl-C stops only that tunnel. If this works, investigate the
  [ingress path](../architecture/kubernetes-cluster.md#argo-cd-over-local-https).
- **Rebuild.** Recreate the missing Secret from the same local pair after
  installing the chart. The existing Mac trust remains valid until expiry.
- **Rollback.** Use the [Helm recovery steps](#ownership-and-recovery)
  with the previously reviewed revision. Reverting the route leaves the
  TLS Secret intact. Verify fallback access. To revoke local trust use
  `security remove-trusted-cert "$cert"` in the user domain. This removes
  trust independently of the cluster.

### Renew the certificate

Check `openssl x509 -checkend 2592000 -noout -in "$cert"` periodically.
A nonzero result means expiry within 30 days or an unreadable certificate.
With approval, retain the old pair for recovery. Define the paths and
`issue_dashboard_cert` from [TLS setup](#set-up-tls-once) without running
the initial issuance again. Confirm the current Secret is still yours.
The server-side apply below sends the key through a pipe without a
last-applied annotation. Stop on ownership conflicts or generation errors.

```sh
next="$tlsdir-next"
replace_dashboard_cert() (
  set -eo pipefail
  argo create secret tls argocd-server-tls --cert="$1/argocd.localhost.crt" \
    --key="$1/argocd.localhost.key" --dry-run=client -o yaml |
    argo apply --server-side --field-manager=kubectl-create -f -
)
issue_dashboard_cert "$next" && replace_dashboard_cert "$next"
curl --noproxy '*' --cacert "$next/argocd.localhost.crt" -fsS -o /dev/null -w '%{http_code}\n' https://argocd.localhost:8443/
```

Allow time for reload and retry the curl command alone. Expect 200.
If the server cannot use the new pair, restore the still-valid old pair
with `replace_dashboard_cert "$tlsdir"` and recheck. Only after success,
archive the old directory privately and put the new files in its place.

```sh
old="$tlsdir-$(date +%Y%m%d%H%M%S)"
test ! -e "$old" && mv "$tlsdir" "$old" && mv "$next" "$tlsdir"
openssl x509 -in "$cert" -noout -subject -dates -sha256 -fingerprint
```

Repeat the [trust and verification steps](#set-up-tls-once) for the new
certificate. After verifying browser access, retire the old trust entry
with `security remove-trusted-cert "$old/argocd.localhost.crt"` if you
previously trusted it. Keep both pairs out of Git.

## Register the project and application

Start with the operator-owned namespace. Create it **only if absent** with
`lab create namespace platform-lab`. On an existing lab, inspect owners,
claims, routes and quotas first. The quota and defaults affect every new
pod here. Stop if the namespace is shared or the changes could disrupt users.

```sh
lab -n platform-lab get deploy,sts,svc,ingress,resourcequota,limitrange,pvc,role,rolebinding
lab get ingress -A
argo get appprojects,applications
lab apply --dry-run=server --validate=strict -f environments/local/access.yaml -f environments/local/projects/ -f environments/local/applications/
lab diff -f environments/local/access.yaml -f environments/local/projects/ -f environments/local/applications/
```

Expect valid manifests. Diff exit 0 means unchanged, 1 means review the
changes and higher values indicate an error. Review the [permissions](../../environments/local/access.yaml)
and [Application](../../environments/local/applications/nginx.yaml). Stop for
any deletion, replacement, competing owner or disruption pending approval.
For an existing registered Nginx Application, skip the first-install commands
and proceed to [activation](#activate-auto-sync). For a new registration,
apply the reviewed access and project, then finish any private authentication.
Create the Application **paused** so you can review the actual diff first.
The local patch only changes the manifest stream. Creation refuses to
overwrite an existing Application.

```sh
lab apply -f environments/local/access.yaml -f environments/local/projects/
lab patch --local -f environments/local/applications/nginx.yaml --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | argo create -f -
argo get application nginx
argo get application nginx -o json | jq '.status | {sync,health,conditions,resources}'
```

A new application can briefly be Unknown, then OutOfSync/Missing. Check
for comparison errors. The five expected targets are Deployment, Service
and Ingress named `nginx`, ResourceQuota `lab-budget` and LimitRange
`container-defaults`. No Namespace, Secret, persistent storage or Helm
release belongs in this diff.

## Activate auto-sync

Fetch the protected branch and compare its SHA with Argo CD's resolved
revision. Inspect the actual Git content and the dashboard's App Diff.

```sh
git fetch origin main
git rev-parse origin/main
git diff origin/main -- tests/kubernetes/workload-basics
argo get application nginx -o jsonpath='{.status.sync.revision}{"\n"}'
```

Require matching SHAs and unchanged local workload inputs. In the dashboard
refresh `nginx` and review App Diff. Expect five additions on a fresh install
or no changes for a healthy existing installation. Resolve any unexpected
drift before continuing. Enabling auto-sync can apply pending changes
immediately. Stop if any resource would be replaced or disrupted.

The Application does not manage itself. After reviewing the policy, inspect
the server-side diff and apply just this file once. Do not reapply it for
routine workload changes.

```sh
argo diff -f environments/local/applications/nginx.yaml
argo apply --validate=strict -f environments/local/applications/nginx.yaml
argo get application nginx -o json | jq '.spec.syncPolicy'
```

Expect `enabled: true`, with `selfHeal`, `prune` and `allowEmpty` false.
Keep shared-resource protection and the namespace exclusion in place.

## Verify auto-sync

For the next approved workload change, run `make validate`, review the
rendered diff and merge through the [normal PR checks](../git-workflow.md#required-ci-checks).
Leave the Sync button alone. To see a successful automated operation,
choose a real change to a managed field. A documentation-only commit can
advance the compared SHA without creating a new operation.

```sh
git fetch origin main
rev=$(git rev-parse origin/main)
argo wait application/nginx --for=jsonpath='{.status.sync.revision}'="$rev" --timeout=300s
argo wait application/nginx --for=jsonpath='{.status.sync.status}'=Synced --timeout=180s
argo wait application/nginx --for=jsonpath='{.status.health.status}'=Healthy --timeout=180s
lab -n platform-lab rollout status deployment/nginx --timeout=120s
argo get application nginx -o json | jq '{
  compared: .status.sync.revision, lastApplied: .status.operationState.syncResult.revision,
  phase: .status.operationState.phase, automated: .status.operationState.operation.initiatedBy.automated,
  conditions: .status.conditions}'
make argocd-status
curl --noproxy '*' --resolve nginx.lab.test:8080:127.0.0.1 -sS -o /dev/null -w '%{http_code}\n' http://nginx.lab.test:8080/
```

Expect Synced, Healthy, the desired replica count (normally two) and HTTP
200. After an automated deployment, expect `Succeeded`, `automated: true`
and the reviewed revision in both SHA fields. The installed controller
polls every 120 seconds with up to 60 seconds of jitter. A brief OutOfSync
period is normal. If it persists, inspect App Diff, conditions and the last
operation. A failed sync may need a corrected commit or reviewed retry.

A manual edit to an already-synced revision can remain OutOfSync. With
self-healing off, a later sync can still overwrite it. Do not edit managed
workloads directly. Removing a resource from Git leaves it live and may
keep the app OutOfSync. Review ownership before any separate cleanup.

## Pause and resume

If delivery must stop, use the dedicated helpers above. This pauses future
automatic operations. It does not cancel an in-progress sync or undo changes.

```sh
argo patch application nginx --type=merge -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}'
argo get application nginx -o json | jq '{policy:.spec.syncPolicy.automated, phase:.status.operationState.phase}'
```

Verify `enabled: false`. For a lasting pause, also set that field to false
in Git through review. Before resuming, inspect all pending changes and
follow [activation](#activate-auto-sync) with the reviewed enabled manifest.
While paused, use a manual dashboard sync only after reviewing the revision
and diff. Keep force, replace and prune off.

## Upgrade and troubleshoot

Review upstream release notes including CRD compatibility. Update the
[chart pin](../../bootstrap/argocd/chart.yaml) from the official
[chart index](https://argoproj.github.io/argo-helm/index.yaml) and review
[values](../../bootstrap/argocd/values.yaml). Verify each image index
with `docker buildx imagetools inspect IMAGE:TAG` using the published
reference. Require linux/arm64 and record its index digest. Keep the
previous revision and protected backups before any upgrade.

```sh
release history argocd
make validate
make argocd-upgrade
make argocd-status
```

Run the upgrade only after review and approval. Expect a new deployed
revision, four Ready components and unchanged application health. Changes
to projects or applications require the separate registration review above.

| Symptom | Inspect and recover |
| --- | --- |
| Preflight fails | Follow [target diagnostics](infrastructure-automation.md#diagnose-a-failed-target). Avoid switching to another cluster. |
| Chart or schema validation fails | Check the version and archive checksum together. Re-run `make validate-argocd`. Never bypass a missing schema. |
| Pods Pending or restarting | Run `argo get events --sort-by=.lastTimestamp` and `argo top pods`. Check image support, VM pressure and limits. Verify recovery with `make argocd-status`. |
| ComparisonError or Unknown | Check `argo describe application nginx` locally. Verify Git access, path, project permissions and the pinned revision. Refresh in the UI. Redact diagnostics before sharing. |
| Sync denied | Check `lab auth can-i create deployments -n platform-lab --as=system:serviceaccount:argocd:argocd-application-controller`. Expect yes here and no in kube-system. Compare Role, bindings and project allowlist. Avoid widening cluster access. |
| Unhealthy or HTTP failure | Check `lab -n platform-lab get pods,ingress,endpointslices` and the [networking runbook](workload-basics.md#networking-and-ingress). Recheck rollout and HTTP. |

## Ownership and recovery

For another application, inventory Helm releases, annotations, immutable
selectors, ingress hosts and claims first. Choose one owner. Record a
backup, restore test and approved handover plan before any Helm migration.
Never uninstall to transfer ownership. Add a reviewed Application under
`environments/local/applications/` referencing existing Git content on `main`.
Review the project, cache, RBAC and CI policy if the scope changes. Validate
and register it separately with manual sync. Only Nginx may opt into
automation. Review each additional Application diff before syncing.

For a bad workload change, revert the source through a reviewed PR,
wait for passing CI and merge, then [verify the reverted revision](#verify-auto-sync).
If paused, review the revert before resuming. Avoid dashboard rollback
while automated sync is enabled.
For an incorrect bootstrap change, restore the last reviewed files and
repeat the registration diff. Removing a file from Git alone does not remove
a live object. For a failed Helm upgrade, inspect `release history argocd`.
Only after checking CRD compatibility and obtaining approval, set
`revision` to the previous successful revision and run
`release rollback argocd "$revision" --wait --timeout 6m`. Restore the
matching Git pins and verify components, sync and HTTP again. Helm rollback
cannot guarantee CRD downgrade or data recovery. Never delete the namespace,
CRDs, Applications or storage as a repair shortcut.

The initial installation, repeated install, server dry-run of an upgrade,
initial manual sync and HTTP checks were tested on the lab. Revision 2
verified the TCP route with the exact local certificate, anonymous API
denial and fallback forwarding. User Keychain trust needs local approval.
Verify the first automatic deployment on the next approved workload change.
Certificate rotation, rollback, private authentication and disaster recovery
were not exercised live.
