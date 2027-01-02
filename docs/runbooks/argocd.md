# Operate Argo CD locally

Read the [ownership decision](../decisions/0004-local-gitops.md) before
onboarding. Use one macOS zsh terminal at the repository root. Stop on
unexpected output. Nginx tracks protected `main` with
[automated sync](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/).
A merge can update the Nginx Deployment, Service and Ingress. Review all
three before merging. After activation, self-healing repairs managed fields even at the same
revision. Removing a manifest leaves the live resource in place.
The operator manages the namespace, quota, defaults, Application, project,
RBAC and Helm release. **Moving a registered five-resource Application?**
[Start the handover before merging](#move-an-existing-nginx-application).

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
On first installation it creates a missing [namespace](../../environments/local/namespaces/argocd/namespace.yaml)
before running Helm hooks. Existing namespace labels are preserved.
Use the [phased review](security-basics.md#rollout-and-rollback) for changes.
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
Find its branch and path, then follow `repoServer` (render) and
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

This section bootstraps a new server before the lab issuer exists. After
[managed TLS handoff](tls.md#installation), skip the manual issuance and
trust steps. Use `make verify-https` and the project CA. Preserve the
original files for rollback. Never apply a second writer to argocd-server-tls.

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

For the complete lab, [`make credentials-status`](security-basics.md#verify-operator-credentials)
verifies the TLS pair and checks unauthenticated API rejection. It does not
attempt a password or infer whether the initial login still works.
Keep the [operator backup](security-basics.md#protect-the-operator-files)
current after certificate renewal.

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

**Retire the bootstrap password only after approval.** Keep the current
session open while verifying the new admin login and the Application list
in a private window. If that fails, stop and use the recovery procedure
below. Once the new password is stored and verified, [Argo CD recommends
removing the initial Secret](https://argo-cd.readthedocs.io/en/stable/getting_started/#4-login-using-the-cli).
This permanently removes the old clipboard source. It does not rotate the
current password. Never remove `argocd-secret`, Redis or TLS credentials.
For this cleanup use the [target helpers](#check-the-target-and-install).

```sh
argo get secret argocd-initial-admin-secret --ignore-not-found -o name
# Only if present and the verified cutover is explicitly approved.
argo delete secret argocd-initial-admin-secret
argo get secret argocd-initial-admin-secret --ignore-not-found -o name
```

Expect the name before removal and empty output afterwards. Confirm a fresh
login again. If access is lost, recover the admin account using the procedure
below. Do not restore or reuse the retired bootstrap password.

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

For a sync denial, distinguish [Argo CD permissions, project scope and the
controller identity](security-basics.md#gitops-authority) before granting access.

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

For cert-manager use [managed renewal](tls.md#renewal) exclusively. The
following manual procedure is only for the original, operator-owned
bootstrap configuration. Stop if a Certificate targets this Secret.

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

## Prepare namespace governance

In a fresh shell define only the `lab` function from
[shell setup](#check-the-target-and-install) and run `make status`
to verify the dedicated target. This step also works without
Argo CD. Existing five-resource installations must use the
[handover](#move-an-existing-nginx-application) instead.

```sh
governance=environments/local/namespaces/platform-lab
lab get namespace platform-lab --ignore-not-found --show-labels
```

Only if absent and provisioning is authorised, run
`lab create --save-config -f "$governance/namespace.yaml"`. Expect
`namespace/platform-lab created`. Skip creation on a known retained lab.
Inspect workloads, claims and existing policies before changing shared
defaults. Stop for unexpected owners, duplicate defaults or insufficient
quota. Never adopt another team's namespace.

```sh
lab -n platform-lab get deploy,sts,pods,pvc,limitrange,resourcequota
lab apply --dry-run=server --validate=strict -f "$governance"
lab diff -f "$governance"
```

Expect three valid objects. Diff exits 0 for identical, 1 for reviewable
differences and higher for errors. Apply only reviewed changes. These
policies affect admission for **all** users of this namespace.

```sh
lab apply --validate=strict -f "$governance"
lab -n platform-lab describe resourcequota lab-budget
lab -n platform-lab describe limitrange container-defaults
```

Expect the [declared budget and defaults](workload-basics.md#inspect-the-budget).
For later updates repeat the review and apply explicitly. To undo an edit,
restore the previous reviewed values and repeat these checks. Preserve
the namespace, claims and existing objects. Standalone exercises stop here.

## Register the project and application

For a new installation [prepare the namespace](#prepare-namespace-governance)
and confirm `applications/nginx` exists on protected main. An existing
Application still watching the previous layout needs the
[handover](#move-an-existing-nginx-application) instead.

```sh
lab -n platform-lab get deploy,sts,svc,ingress,resourcequota,limitrange,pvc,role,rolebinding
lab get ingress -A
argo get appprojects,applications
lab apply --dry-run=server --validate=strict -f environments/local/access.yaml -f environments/local/projects/lab.yaml -f environments/local/applications/nginx.yaml
lab diff -f environments/local/access.yaml -f environments/local/projects/lab.yaml -f environments/local/applications/nginx.yaml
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
lab apply -f environments/local/access.yaml -f environments/local/projects/lab.yaml
lab patch --local -f environments/local/applications/nginx.yaml --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | argo create -f -
argo get application nginx
argo get application nginx -o json | jq '.status | {sync,health,conditions,resources}'
```

A new application can briefly be Unknown, then OutOfSync/Missing. Check
for comparison errors. The three expected targets are Deployment, Service
and Ingress named `nginx`. No Namespace, quota, LimitRange, Secret, storage or Helm
release belongs in this diff.

## Move an existing Nginx Application

Use this once for a lab where Argo CD still owns five objects. Fresh
installations skip it. Keep one macOS zsh terminal open across the merge.
At the repository root, define the [dedicated helpers](#check-the-target-and-install)
and run `make status`. Confirm the dedicated engine, API and three Ready nodes. Run each step separately. Stop on a failed check,
unfamiliar owner, active operation, replacement or workload diff. Keep the
cluster running. No Helm upgrade, workload apply, deletion or forced sync
is needed.

### Before merging the path change

Freeze other merges and syncs. Verify CI, the old Git revision and a
healthy five-object Application. Record the revision and UIDs for rollback.
The Git revision preserves the old definitions. Stop if there is live drift.

```sh
set -o pipefail
git fetch origin main
old=$(git rev-parse origin/main)
echo "$old"
argo get application nginx -o json | jq -e --arg old "$old" '
  .status.sync.revision==$old and .status.sync.status=="Synced" and
  .status.health.status=="Healthy" and .operation==null and
  (.status.resources|length)==5 and .spec.syncPolicy.automated.prune==false'
git cat-file -e "${old}:$(argo get application nginx -o jsonpath='{.spec.source.path}')/kustomization.yaml"
inventory() {
  lab -n platform-lab get deploy/nginx svc/nginx ingress/nginx resourcequota/lab-budget limitrange/container-defaults -o json |
    jq -r '.items[] | [.kind,.metadata.name,.metadata.uid,.metadata.annotations["argocd.argoproj.io/tracking-id"]] | @tsv' | sort
}
before=$(inventory)
echo "$before"
lab -n platform-lab get pods,pvc
```

Expect five `nginx:` tracking IDs and two Ready pods. Save `old` and
the inventory output outside the repository for use if the terminal closes. Check the previous
source exists at that commit. If main has **already moved**, recover the
last verified five-object SHA from Git history, confirm its source exists
and compare it to the live objects before using that SHA as `old`.

With approval, pause and pin together. A pause alone still allows comparison
against a path that will disappear at merge. Keep the old patch until the
new path exists. This changes the Application only.

```sh
pin=$(jq -nc --arg rev "$old" '{spec:{source:{targetRevision:$rev},syncPolicy:{automated:{enabled:false}}}}')
argo patch application nginx --type=merge -p "$pin"
argo get application nginx -o json | jq -e --arg old "$old" '
  .spec.source.targetRevision==$old and .spec.syncPolicy.automated.enabled==false and .operation==null'
```

Require true. Keep this terminal open. In GitHub, merge the reviewed PR
only after **YAML lint** and **Kubernetes schemas** pass.
Leave the Application pinned if the merge is delayed.

### After merge, while paused

Use the merged checkout. Compare the reviewed revision and rendered Nginx
objects. Review the policy and permission changes before applying anything.

```sh
git switch main
git pull --ff-only origin main
rev=$(git rev-parse HEAD)
git status --short --branch
governance=environments/local/namespaces/platform-lab
policies=(-f "$governance/limitrange.yaml" -f "$governance/resourcequota.yaml")
app=environments/local/applications/nginx.yaml
kubectl kustomize applications/nginx
lab diff "${policies[@]}"
lab diff -f environments/local/access.yaml -f environments/local/projects/lab.yaml
```

Expect the same resource names, specifications and labels. Only the two
policies lose Argo tracking. The writer Role and project lose the two policy
kinds. Missing last-applied annotations can result in metadata additions.
Diff exit 1 means changes to review. Higher values are errors.

Replace the entire source to remove the old inline namespace patch. A plain
apply can retain that field on an Application created without a last-applied
annotation. The guard requires a paused Application.

```sh
source_patch() {
  lab create --dry-run=client -f - -o json | jq -c '
    [{op:"test",path:"/spec/syncPolicy/automated/enabled",value:false},
     {op:"replace",path:"/spec/source",value:.spec.source}]'
}
switch_source=$(source_patch <"$app")
argo patch application nginx --type=json -p "$switch_source" --dry-run=server -o json | jq '.spec.source'
lab apply --dry-run=server --validate=strict "${policies[@]}" -o json |
  jq -e '(.items|length)==2 and all(.items[]; .metadata.annotations["argocd.argoproj.io/tracking-id"]==null)'
```

Require `applications/nginx` on `main` without a patch, and true for
the tracking check. If a tracking ID would remain, stop and inspect the
previous field ownership. Then apply only the reviewed changes.

```sh
argo patch application nginx --type=json -p "$switch_source"
argo wait application/nginx --for=jsonpath='{.status.sync.revision}'="$rev" --timeout=300s
argo get application nginx -o json | jq '{resources:.status.resources,conditions:.status.conditions}'
```

Review App Diff. The policies may appear as extras until tracking clears.
Never select Prune. Leave the three Nginx objects untouched.

```sh
lab apply --validate=strict "${policies[@]}"
lab apply --validate=strict -f environments/local/access.yaml -f environments/local/projects/lab.yaml
inventory
test "$(inventory | cut -f1-3)" = "$(echo "$before" | cut -f1-3)" && echo "Original UIDs preserved"
lab -n platform-lab describe resourcequota lab-budget
lab -n platform-lab describe limitrange container-defaults
argo get application nginx -o json | jq '{sync:.status.sync,health:.status.health,resources:.status.resources}'
```

Require `Original UIDs preserved` and unchanged budgets. Refresh the dashboard.
Expect three tracked objects (Deployment, Service, Ingress), Synced and Healthy.
Verify the controller can still patch Nginx but cannot change the two policies.
These checks require impersonation rights. Expect `yes`, `no`, `no` in order.
An expected denial returns exit code 1. Stop on an error or unexpected grant.

```sh
for resource in deployments.apps resourcequotas limitranges; do
  lab -n platform-lab auth can-i patch "$resource" \
    --as=system:serviceaccount:argocd:argocd-application-controller \
    --as-group=system:authenticated --as-group=system:serviceaccounts --as-group=system:serviceaccounts:argocd
done
```

Verify two Ready replicas and HTTP 200 using [verification](#verify-auto-sync).
Only then [activate auto-sync](#activate-auto-sync) and verify again.

### Handover rollback

If the merge was cancelled, confirm main still contains the original path.
Run `git show "${old}:environments/local/applications/nginx.yaml" | argo apply -f -`
only after verifying the live diff and original SHA. If the handover fails
after merge, keep automation paused. With approval, restore the old access
and project from the recorded commit, then restore its source pinned to
that commit. Run only the steps needed for changes already applied.

```sh
git show "${old}:environments/local/access.yaml" | lab apply -f -
git show "${old}:environments/local/projects/lab.yaml" | lab apply -f -
rollback=$(git show "${old}:environments/local/applications/nginx.yaml" | source_patch |
  jq -c --arg rev "$old" '.[1].value.targetRevision=$rev')
argo patch application nginx --type=json -p "$rollback"
argo wait application/nginx --for=jsonpath='{.status.sync.revision}'="$old" --timeout=300s
inventory
```

If the two policies were released, check they still have the original UIDs
and no competing owner. Review the five-object diff and use a manual sync
with pruning, force and replace off only if the changes restore tracking
alone. Confirm the original inventory, health and HTTP response. Return to
`main` only after a reviewed revert restores the old path or a corrected
migration passes the checks above.

## Activate auto-sync

Fetch the protected branch and compare its SHA with Argo CD's resolved
revision. Inspect the actual Git content and the dashboard's App Diff.

```sh
git fetch origin main
git rev-parse origin/main
git diff origin/main -- applications/nginx environments/local
argo get application nginx -o jsonpath='{.status.sync.revision}{"\n"}'
```

Require matching SHAs and unchanged local workload inputs. In the dashboard
refresh `nginx` and review App Diff. Expect three additions on a fresh install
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

Require `enabled` and `selfHeal` true, `prune` and `allowEmpty` false and
three bounded retries (5s, 10s, 20s). A bootstrap diff must never include
a requested operation or cascade finalizer.
Keep shared-resource protection enabled and namespace policy outside the application.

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
make argocd-verify REVISION="$rev"
make argocd-diff
curl --noproxy '*' --resolve nginx.lab.test:8080:127.0.0.1 -sS -o /dev/null -w '%{http_code}\n' http://nginx.lab.test:8080/
```

Expect Synced, Healthy, the desired replica count (normally two) and HTTP
200. After an automated deployment, expect `Succeeded`, `automated: true`
and the reviewed revision in both SHA fields. The installed controller
polls every 120 seconds with up to 60 seconds of jitter. A brief OutOfSync
period is normal. If it persists, inspect App Diff, conditions and the last
operation. A failed sync may need a corrected commit or reviewed retry.

The diff command renders the compared commit from local Git, adds the
expected tracking annotations in memory and previews changes via Kubernetes
dry runs. A reported difference makes Make exit nonzero. Check errors
separately and confirm the dashboard App Diff, especially for extra
resources absent from Git. To inspect the operator-managed policy itself
use `argo diff -f environments/local/applications/nginx.yaml` from the
reviewed checkout. Neither command deploys anything.

For a delivery drill, use a separate commit with a temporary annotation
only on Deployment metadata, outside `spec.template`. Record that commit
and review the rendered diff. After merge, check the actual value with
`lab -n platform-lab get deployment nginx -o json | jq '.metadata.annotations["project2027.dev/delivery-check"]'`.
Require the expected value and a successful automated operation at the
merge SHA. Revert only the drill commit on a fresh branch from updated
main with `git revert --no-commit "$drill_commit"` (set `drill_commit` to
the recorded SHA). Review, validate, commit and merge through the same PR
process. Repeat verification at the new SHA and require a null annotation.
Do not restore it with a live patch.

## Controlled drift and recovery

Only on the dedicated, idle lab with approval, freeze merges and manual
syncs. Use the [helpers above](#check-the-target-and-install), verify the
current main SHA as above and record the operation time and pod UIDs.
Require two Ready pods, no HPA, no active operation, a clean diff and
`maxSurge: 1` on main. This field controls extra pods during a rollout.
Changing it on a stable Deployment leaves the pod template untouched.

```sh
pods() { lab -n platform-lab get pods -l app.kubernetes.io/name=nginx -o custom-columns=NAME:.metadata.name,UID:.metadata.uid; }
pods
lab -n platform-lab get hpa
git show "$rev":applications/nginx/deployment.yaml | grep maxSurge
argo patch application nginx --type=merge -p '{"spec":{"syncPolicy":{"automated":{"enabled":false,"selfHeal":false}}}}'
argo get application nginx -o json | jq -e '.operation==null and .spec.syncPolicy.automated.enabled==false and .spec.syncPolicy.automated.selfHeal==false'
```

Require true before changing the field. The controller still compares
live objects with Git while automatic operations are paused.

```sh
change_surge() {
  lab -n platform-lab patch deployment nginx --type=json -p "$(jq -nc --argjson old "$1" --argjson new "$2" '
    "/spec/strategy/rollingUpdate/maxSurge" as $field |
    [{op:"test",path:$field,value:$old},{op:"replace",path:$field,value:$new}]')"
}
change_surge 1 2
argo wait application/nginx --for=jsonpath='{.status.sync.status}'=OutOfSync --timeout=90s
make argocd-diagnose
make argocd-diff
```

Expect only the Deployment OutOfSync, health Healthy, live 2 versus
desired 1, and a nonzero diff. Kubernetes may also increment the Deployment
generation in the preview. Stop for any unrelated changes. To abort
while paused, run `change_surge 2 1`, confirm a clean diff and restore
the previously reviewed policy. Never overwrite an unexpected value.

To test self-healing, confirm main is unchanged and the reviewed policy
has both flags enabled. Review the **policy** diff below. Resume only for
this known single-field deviation. Do not click Sync.

```sh
git fetch origin main
test "$(git rev-parse origin/main)" = "$rev" && git diff --exit-code origin/main -- environments/local/applications/nginx.yaml
argo diff -f environments/local/applications/nginx.yaml
```

Expect the two switches to change back. After review run the following commands.

```sh
argo apply --validate=strict -f environments/local/applications/nginx.yaml
argo wait application/nginx --for=jsonpath='{.status.sync.status}'=Synced --timeout=180s
make argocd-verify REVISION="$rev"
make argocd-diff
lab -n platform-lab get deployment nginx -o jsonpath='{.spec.strategy.rollingUpdate.maxSurge}{"\n"}'
pods
```

Require a **new** successful automated operation at the same SHA, the
value 1, no diff and unchanged UIDs. If recovery stalls, diagnose before
any correction. Pause again if necessary and use the abort path above.

**Observed on the lab, 31 December 2026 (UTC)** — Argo CD v3.6.7 delivered
the annotation at `bec0ba6` automatically at 01:19:57. With both flags
paused, the Deployment alone became OutOfSync at 01:21:21. After restoring
the policy, a second automated operation at the **same SHA** succeeded
at 01:21:39. The controller restored `maxSurge` from 2 to 1. Both pod UIDs
were unchanged, the diff was clean and the HTTP route returned 200.

## Resource protection

Self-healing can recreate a missing desired object. Pruning removes a
tracked object absent from Git. `allowEmpty: false` guards an empty render
when automatic pruning is enabled. It cannot protect a partial removal.
Application deletion is separate. Avoid cascade finalizers and dashboard
cascade actions. The Nginx writer has no workload delete verb. The project
excludes namespaces, claims and StatefulSets. Its kind restrictions cannot
distinguish a web server from a database running in a Deployment. Keep
shared resources and databases separate and review the rendered workload.
Before adopting any critical object, review backups, reclaim policy and
restore tests. Require explicit approval and per-resource
[`Prune=false,Delete=false`](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/)
on the `argocd.argoproj.io/sync-options` annotation for retained data.
These controls cannot recover lost storage or prevent Kubernetes namespace
deletion. No critical object needs adoption in this lab.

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

The Helm release owns all four Argo CD policies. Its server rule replaces
the upstream allow-all under the same name. The controller and repository
metrics selectors are limited to monitoring. Review [ingress tests](security-basics.md#stage-and-verify-ingress)
before and after upgrades. Keep direct Kubernetes access for recovery.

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
| Failed or exhausted retries | Run `make argocd-diagnose`. Inspect operation phase, retry count, conditions and events. Correct bad desired state via PR. After a transient issue clears, review the SHA and diff before a manual retry with pruning disabled. |
| SharedResourceWarning or conflict | Inspect tracking annotations and `release list -A`. Resolve competing ownership first. Never force or replace. |
| Synced but unhealthy | Inspect the ReplicaSet, pod readiness and EndpointSlices via `make argocd-diagnose`. A successful apply alone does not prove availability. |
| Sync denied | Follow the [group-aware access checks](security-basics.md#workload-identity-audit). Expect deployment patch access in platform-lab and denial in kube-system. Compare Role, bindings and project allowlist. Avoid widening cluster access. |
| Unhealthy or HTTP failure | Check `lab -n platform-lab get pods,ingress,endpointslices` and the [networking runbook](workload-basics.md#networking-and-ingress). Recheck rollout and HTTP. |

## Ownership and recovery

For another application, inventory Helm releases, annotations, immutable
selectors, ingress hosts and claims first. Choose one owner. Record a
backup, restore test and approved handover plan before any Helm migration.
Never uninstall to transfer ownership. Add a reviewed Application under
`environments/local/applications/` referencing existing Git content on `main`.
Review the project, cache, RBAC and CI policy if the scope changes. Validate
and register it separately with manual sync. Nginx and [monitoring](monitoring.md) have
separate approvals for automation. Review each additional Application diff before syncing.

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

The source change, rollback patch, tracking removal and reduced permissions
were validated with server dry runs. These checks do not complete the live
handover. The initial installation, repeated install, server dry-run of an upgrade,
initial manual sync and HTTP checks were tested on the lab. Revision 2
verified the TCP route with the exact local certificate, anonymous API
denial and fallback forwarding. User Keychain trust needs local approval.
Certificate rotation, rollback, private authentication and disaster recovery
were not exercised live.
