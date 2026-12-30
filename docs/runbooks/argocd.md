# Operate Argo CD locally

Read the [ownership decision](../decisions/0004-local-gitops.md) before
onboarding. Use one macOS zsh terminal at the repository root. Stop on
unexpected output. A Git merge changes the desired revision. It never
starts a sync, enables self-healing or prunes resources in this setup.

## Check the target and install

Complete [setup](infrastructure-setup.md) first. Repeat the shell setup
in each new terminal. These helpers target only the dedicated client.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
lab() { kubectl --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 "$@"; }
argo() { lab -n argocd "$@"; }
release() { helm --kubeconfig="$HOME/.kube/project2027.yaml" --kube-context k3d-project2027 -n argocd "$@"; }
make preflight
make status
make validate-argocd
release list -A
lab get ns argocd platform-lab --ignore-not-found
lab get crd applications.argoproj.io appprojects.argoproj.io applicationsets.argoproj.io --ignore-not-found
```

Expect the dedicated engine, three Ready nodes, the pinned CLI, a verified
chart checksum, successful lint and valid GitOps and RBAC resources. The
last three commands check ownership. On first install, investigate any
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
ApplicationSet should read 0/0. A completed Redis init Job is normal.
There should be no public Service or Ingress for the dashboard.

## Local dashboard and repository access

```sh
lsof -nP -iTCP:9090 -sTCP:LISTEN
make argocd-dashboard
```

No listener (exit 1) means the port is available. If occupied, choose a
free port with `make argocd-dashboard ARGOCD_PORT=9091`. Keep the forward
running and visit [local HTTPS](https://127.0.0.1:9090) on the selected
port. Verify the forward is yours before trusting the lab certificate.
Ctrl-C ends the tunnel. In another private terminal with the helpers above,
copy the initial password to the Mac clipboard without logging it.

```sh
argo get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -D | pbcopy
```

Sign in as `admin`, clear the clipboard with `pbcopy </dev/null` and change
the password under User Info. Use a password manager. Never paste a
credential into Git, chat or command arguments. After rotation use the
new password. For lost access use the
[upstream recovery procedure](https://argo-cd.readthedocs.io/en/stable/faq/).

The public GitHub source uses anonymous read-only HTTPS. No repository
Secret is needed. If it becomes private, apply the project first. In
Settings → Repositories → Connect Repository choose HTTPS, the exact
project URL ending in `.git` and project `project2027`. Enter your GitHub
username and a short-lived fine-grained token restricted to this repository
with Contents read-only. Verify Successful, refresh the app, then revoke
any superseded token. Store credentials only through Argo CD's protected
repository settings. Kubernetes Secrets require restricted RBAC and
appropriate backup protection. Keep TLS verification enabled.

## Register the project and application

Start with the operator-owned namespace. Create it **only if absent** with
`lab create namespace platform-lab`. On an existing lab, inspect owners,
claims, routes and quotas first. The quota and defaults affect every new
pod here. Stop if the namespace is shared or the changes could disrupt users.

```sh
lab -n platform-lab get deploy,sts,svc,ingress,resourcequota,limitrange,pvc,role,rolebinding
lab get ingress -A
argo get appprojects,applications
lab apply --dry-run=server --validate=strict -f clusters/local/access.yaml -f clusters/local/projects/ -f clusters/local/applications/
lab diff -f clusters/local/access.yaml -f clusters/local/projects/ -f clusters/local/applications/
```

Expect valid manifests. Diff exit 0 means unchanged, 1 means review the
changes and higher values indicate an error. Review the [permissions](../../clusters/local/access.yaml)
and [Application](../../clusters/local/applications/nginx.yaml). Stop for
any deletion, replacement, competing owner or disruption pending approval.
Apply only the reviewed objects. For private access finish authentication
between the first and second commands.

```sh
lab apply -f clusters/local/access.yaml -f clusters/local/projects/
lab apply -f clusters/local/applications/
argo get application nginx
argo get application nginx -o json | jq '.status | {sync,health,conditions,resources}'
```

A new application can briefly be Unknown, then OutOfSync/Missing. Check
for comparison errors. The five expected targets are Deployment, Service
and Ingress named `nginx`, ResourceQuota `lab-budget` and LimitRange
`container-defaults`. No Namespace, Secret, persistent storage or Helm
release belongs in this diff.

## Review and sync manually

Fetch the protected branch and compare its SHA with Argo CD's resolved
revision. Inspect the actual Git content and the dashboard's App Diff.

```sh
git fetch origin main
git rev-parse origin/main
git diff origin/main -- tests/kubernetes/workload-basics
argo get application nginx -o jsonpath='{.status.sync.revision}{"\\n"}'
```

Require matching SHAs and no local source changes before using the local
render for review. In the dashboard open `nginx`, refresh and review each
resource. A fresh install should show five additions only. If already
Synced, skip the sync. Otherwise select Sync and the reviewed commit.
Leave prune, force, replace and automatic sync off. Cancel if the revision
or changes differ. Alternatively, for the same reviewed SHA, use this
one-time operation from the terminal **instead of** clicking Sync.

```sh
rev=$(git rev-parse origin/main)
argo get application nginx -o json | jq -e --arg rev "$rev" '
  .status.sync.revision==$rev and .status.sync.status=="OutOfSync" and
  .operation==null and .spec.syncPolicy.automated==null and
  (.status.resources | length==5 and all(.[]; .namespace=="platform-lab" and .requiresPruning!=true))' &&
  argo patch application nginx --type=merge -p "$(jq -cn --arg rev "$rev" \
    '{operation:{sync:{revision:$rev,prune:false,syncOptions:["FailOnSharedResource=true"]}}}')"
```

The guard checks scope and current operation. It cannot replace human
diff review. The following commands verify convergence and the local route.

```sh
argo wait application/nginx --for=jsonpath='{.status.sync.status}'=Synced --timeout=180s
argo wait application/nginx --for=jsonpath='{.status.health.status}'=Healthy --timeout=180s
lab -n platform-lab rollout status deployment/nginx --timeout=120s
make argocd-status
curl --noproxy '*' --resolve nginx.lab.test:8080:127.0.0.1 -sS -o /dev/null -w '%{http_code}\\n' http://nginx.lab.test:8080/
```

Expect Synced, Healthy, two Ready replicas and HTTP 200. A changed Git
revision can produce OutOfSync until the next approved manual operation.
Never apply the workload directly while Argo CD owns it.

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
`clusters/local/applications/` referencing existing Git content on `main`.
Review the project, cache, RBAC and CI policy if the scope changes. Validate
and register as above. Review its own diff and use the UI to sync.

For a bad workload change, revert the source through a reviewed PR,
wait for passing CI and merge, then review and sync the reverted revision.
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
loopback dashboard, manual sync and HTTP checks were tested on the lab.
Live upgrade, rollback, private authentication and disaster recovery were
not exercised.
