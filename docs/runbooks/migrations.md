# One-time migrations

These procedures move an existing lab to a newer repository layout. A fresh
installation skips all of them. Check the first step of each to see whether
your lab still needs it. Delete a procedure once every lab has completed it.

## Move an existing Nginx Application

Use this once for a lab where Argo CD still owns five objects. Fresh
installations skip it. Keep one macOS zsh terminal open across the merge.
At the repository root, define the [dedicated helpers](argocd.md#check-the-target-and-install)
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
governance=environments/local/platform-lab
policies=(-f "$governance/limitrange.yaml" -f "$governance/resourcequota.yaml")
app=environments/local/applications/nginx.yaml
kubectl kustomize applications/nginx
lab diff "${policies[@]}"
lab diff -f environments/local/platform-lab/access.yaml -f environments/local/projects/lab.yaml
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
lab apply --validate=strict -f environments/local/platform-lab/access.yaml -f environments/local/projects/lab.yaml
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

Verify two Ready replicas and HTTP 200 using [verification](argocd.md#verify-auto-sync).
Only then [activate auto-sync](argocd.md#activate-auto-sync) and verify again.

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

## Move to separate Grafana values

Only for an existing `monitoring` Application with one values file.
Fresh installations use both files from the start. Operators register the
Application itself. Merging its YAML alone leaves the live Application
reading only the stack file, which would lose the Grafana overrides.
The local comparison produced identical output for 80 Helm and 14
Kustomize resources. Verify the live comparison before resuming sync.

Use the [first installation shell functions](monitoring.md#first-installation) and keep
the same shell throughout. Coordinate the merge so main stays stable.
**Before merging**, record the current revision and Grafana identities.
Stop unless the check returns true. Save the printed SHA and UIDs for
rollback. The single values file at that SHA must still include Grafana.

```sh
app=environments/local/applications/monitoring.yaml
git fetch origin main
old=$(git rev-parse origin/main)
echo "$old"
git show "$old:observability/prometheus/values.yaml" | grep '^grafana:'
argo get application monitoring -o json | jq -e --arg old "$old" '
  .status.sync.revisions[1]==$old and .status.sync.status=="Synced" and
  .status.health.status=="Healthy" and .operation==null and
  .spec.sources[1].targetRevision=="main" and
  .spec.sources[0].helm.valueFiles==["$values/observability/prometheus/values.yaml"]'
grafana_ids() {
  mon get deployment/monitoring-grafana pvc/grafana-data -o custom-columns=NAME:.metadata.name,UID:.metadata.uid
  mon get pods -l app.kubernetes.io/name=grafana -o custom-columns=NAME:.metadata.name,UID:.metadata.uid
}
grafana_ids
```

Pause automatic sync and pin the old checkout together. Confirm the output
shows `false`, the saved SHA and no operation. Leave other Applications alone.

```sh
pin_monitoring() {
  git show "$old:$app" | lab patch --local -f - --type=json -p "[
    {\"op\":\"replace\",\"path\":\"/spec/syncPolicy/automated/enabled\",\"value\":false},
    {\"op\":\"replace\",\"path\":\"/spec/sources/1/targetRevision\",\"value\":\"$old\"}
  ]" -o yaml | argo apply -f -
}
pin_monitoring
argo get application monitoring -o json | jq '[.spec.syncPolicy.automated.enabled,.spec.sources[1].targetRevision,.operation]'
```

Merge the reviewed PR after CI passes. From a clean checkout update main,
validate both inputs and preview the new registration with sync still off.

```sh
git switch main
git pull --ff-only origin main
make validate-monitoring
lab patch --local -f "$app" --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}' -o yaml | argo apply -f -
argo wait --for=jsonpath='{.status.sync.revisions[1]}'="$(git rev-parse HEAD)" application/monitoring --timeout=5m
argo get application monitoring -o json | jq '{
  files:.spec.sources[0].helm.valueFiles,auto:.spec.syncPolicy.automated.enabled,
  sync:.status.sync.status,health:.status.health.status,conditions:.status.conditions,
  changes:[.status.resources[]|select(.status!="Synced" or .requiresPruning)]}'
```

Expect stack then Grafana values, automatic sync off, Synced/Healthy and
no errors or changes. Check the Argo CD diff. Stop on unexpected differences,
missing resources or pruning. Only after a clean preview restore the policy.

```sh
argo apply -f "$app"
grafana_ids
make monitoring-status
make monitoring-targets
```

Expect unchanged UIDs, healthy data sources and the same [dashboard inventory](monitoring.md#grafana-dashboards).
The pin and preview commands were tested locally in Bash and zsh. The live
handover still requires the checks above.
If the preview fails, run `pin_monitoring` again to restore the previous
registration and SHA with sync paused. Resolve the issue or revert the
layout through a reviewed PR. Repeat the paused preview from corrected
main before resuming. Never remove the claim or reinstall Grafana.
