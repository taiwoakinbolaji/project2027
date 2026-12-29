# Persistent storage on project2027

Follow one file from a StatefulSet to the [Colima disk](../architecture/kubernetes-cluster.md#where-local-data-lives).
Work from the repository root in one dedicated macOS zsh session. Use
synthetic data only. Stop on any error, unfamiliar resource or identity
change. All provisioning, writes, replacements and cleanup are manual.

Run [Select the target](workload-basics.md#select-the-target) first. This
defines `lab_api` for the dedicated kubeconfig and context, `workload` for
`platform-lab` and `lesson` for shared inputs. Require a passing
`make status` on `colima-project2027`. Never switch the global context.

```sh
set -o pipefail
storage=tests/kubernetes/storage-basics
pod=storage-demo-0
claim=data-storage-demo-0
node_docker() { docker --context colima-project2027 "$@"; }
command -v shasum
```

The variables identify the manifests, first ordinal and expected claim.
Expect a path to the Mac checksum utility. Use the
[setup guide](infrastructure-setup.md) if prerequisites are missing.

## Inspect the storage stack

```sh
lab_api get storageclass
lab_api get storageclass local-path -o json |
  jq '{provisioner,volumeBindingMode,reclaimPolicy,allowVolumeExpansion}'
lab_api get pv
lab_api get pvc -A
lab_api get csidrivers
lab_api api-resources --api-group=snapshot.storage.k8s.io
lab_api -n kube-system get deployment local-path-provisioner -o wide
lab_api -n kube-system get pods -l app=local-path-provisioner -o wide
base=$(lab_api -n kube-system get cm local-path-config -o json |
  jq -er '.data["config.json"] | fromjson | .nodePathMap[] |
    select(.node=="DEFAULT_PATH_FOR_NON_LISTED_NODES") | .paths[0]')
echo "$base"
```

Confirm the default marker, `rancher.io/local-path`, delayed binding and
`Delete`. A null expansion flag means expansion is disabled. Check existing
volumes, claims and drivers before provisioning. Expect one Ready
provisioner replica. Compare its image and configured fallback path with
[the discovery snapshot](../architecture/kubernetes-cluster.md#where-local-data-lives).
A node-specific override takes precedence. The bound PV is authoritative.

```sh
node_docker info --format '{{.Name}} {{.DockerRootDir}}'
storage_mount() {
  node_docker inspect "$1" | jq -e --arg dir "$2" '.[0].Mounts |
    map(select(.Destination as $d | $dir==$d or ($dir|startswith($d+"/")))) |
    max_by(.Destination|length) | select(.!=null) | {Type,Destination,Source,RW}'
}
for node in k3d-project2027-server-0 k3d-project2027-agent-{0,1}; do
  echo "$node"
  storage_mount "$node" "$base"
  node_docker exec "$node" sh -c 'if test -d "$1"; then ls -ld "$1"; else echo "Base absent"; fi; df -h "${1%/*}"' sh "$base"
done
colima ssh --profile project2027 -- df -h /var/lib/docker
```

The function finds the longest matching Docker mount. Compare the three
sources and the filesystem reported inside each node with the guest
Docker disk. Expect separate volume sources on one filesystem. An absent
base before the first claim is normal. Do not create directories by hand,
edit the Docker volume or run the provisioner's teardown script.

## Validate without provisioning

```sh
yamllint "$storage"
lab_api kustomize "$storage"
workload apply --dry-run=client --validate=strict -k "$storage" -o name
```

Expect exactly a headless Service and StatefulSet. Kustomize supplies the
namespace and matching selectors. Inspect the [Service](../../tests/kubernetes/storage-basics/service.yaml)
and [StatefulSet](../../tests/kubernetes/storage-basics/statefulset.yaml).

- `clusterIP: None` and `serviceName: storage-demo` govern stable DNS
  identity, including `storage-demo-0.storage-demo.platform-lab.svc.cluster.local`.
  No ports are needed because the container only handles files.
- One replica starts at ordinal zero. The `data` entry in
  `volumeClaimTemplates` produces `data-storage-demo-0`. The matching
  volume mount maps that claim to `/data`. Each additional ordinal would
  consume a separate claim. Keep this lab at one replica.
- The template explicitly requests `local-path`, 256Mi and
  `ReadWriteOnce`. Both StatefulSet claim retention settings are
  `Retain`. See [failure boundaries](../architecture/kubernetes-cluster.md#identity-retention-and-failure-boundaries).
- The pinned [BusyBox index](https://hub.docker.com/v2/repositories/library/busybox/tags/1.37.0-glibc)
  supports Linux ARM64 and AMD64. The idle shell handles termination and
  leaves the data alone. UID/GID 65534 runs with a read-only image, no
  capabilities, privilege escalation, API token or Service environment
  variables, and runtime-default seccomp. The probe checks write permission.
  Only the later file and checksum exercise verifies persistence.

On 29 December 2026 `platform-lab` was absent. To repeat the non-persisting
schema and admission check in that case only, change the namespace in a
stream. **Keep the server dry-run flag. Never deploy this stream.**

```sh
lab_api kustomize "$storage" |
  sed 's/^  namespace: platform-lab$/  namespace: default/' |
  lab_api --namespace=default create --dry-run=server --validate=strict -f -
```

Both objects, their representative pod and claim, and the optional
scratch pair passed server dry runs on project2027. The file transfer,
checksum and identity checks also passed a local simulation with mock
Kubernetes responses. Actual binding, I/O, replacement and reclaim
behaviour still need the manual exercises below.

## Prepare the shared namespace

```sh
lab_api get namespace platform-lab --ignore-not-found --show-labels
```

If absent, only when ready to provision, reuse the existing definition.
Skip creation for your own retained namespace. Never adopt another lab.

```sh
lab_api create --save-config -f "$lesson/namespace.yaml"
```

Inspect the shared policies, consumers and any storage left by an earlier
run. A fresh setup can be empty. If any demo object or claim already
exists, stop and review its ownership and data before resuming.

```sh
workload get resourcequota,limitrange,statefulset,pod,pvc,service
```

If **both policies are absent**, create only those two existing inputs
with the explicit namespace from `workload`. This avoids starting Nginx.
If the policy set is partial or unfamiliar, resolve ownership first.

```sh
workload create --save-config -f "$lesson/limitrange.yaml" -f "$lesson/resourcequota.yaml"
```

```sh
workload describe resourcequota lab-budget
workload describe limitrange container-defaults
workload apply --dry-run=server --validate=strict -k "$storage"
```

Require room for one pod, 10m/8Mi CPU and memory requests, 50m/32Mi
limits and a 256Mi claim. The container sets all four values explicitly.
The [shared policies](workload-basics.md#inspect-the-budget) set defaults
and a six-pod budget without a PVC count or storage quota. With two Nginx
pods, expect three pods, 110m/72Mi requests and 450m/160Mi limits.
Check live usage and disk space too. Pause the storage exercise before
scaling Nginx to six. Require two successful server dry-run results.

## Provision and trace the claim

```sh
workload apply -k "$storage"
workload get pvc "$claim" --watch
```

Watch for Pending → Bound, then press Ctrl-C. Binding may finish before
the watch starts. If the claim is not yet visible, inspect the StatefulSet
and retry the watch. The delayed-binding class waits for a schedulable
consumer. The optional disposable exercise isolates this delay.

```sh
workload rollout status statefulset/storage-demo --timeout=180s
workload get statefulset/storage-demo service/storage-demo pod/"$pod" pvc/"$claim" -o wide
workload describe pvc "$claim"
workload events --for "persistentvolumeclaim/$claim"
workload events --for "pod/$pod"
pv=$(workload get pvc "$claim" -o json | jq -er 'select(.status.phase=="Bound") | .spec.volumeName')
node=$(workload get pod "$pod" -o json | jq -er '.spec.nodeName')
lab_api get pv "${pv:?Claim not bound}" -o json |
  jq '{claim:.spec.claimRef.name,capacity:.spec.capacity,policy:.spec.persistentVolumeReclaimPolicy,
       nodeAffinity:.spec.nodeAffinity,path:(.spec.hostPath.path // .spec.local.path)}'
volume_dir=$(lab_api get pv "$pv" -o json | jq -er '.spec.hostPath.path // .spec.local.path')
storage_mount "${node:?Pod not scheduled}" "${volume_dir:?Missing path}"
node_docker exec "$node" ls -ld "$volume_dir"
workload exec "$pod" -- df -h /data
```

Expect one Ready replica, a Bound 256Mi RWO claim and a matching
`claimRef`. Compare the PV affinity with the pod's node. The path is
inside that node container. Replace the matching mount destination
prefix with its Docker source to locate the corresponding directory
inside Colima. `df` can report the whole disk. Never fill it to test limits.

## Write and record the original

Use a fresh claim. Check the controller UID, pod UID, claim UID and PV
identity before any replacement. Keep this shell open. The record goes
in a private directory on the Mac outside Git and outside Colima.

```sh
umask 077
backup=$(mktemp -d "$HOME/project2027-storage.XXXXXXXX")
echo "$backup"
set_uid=$(workload get sts storage-demo -o jsonpath='{.metadata.uid}')
owned_pod_uid() {
  workload get pod "$pod" -o json | jq -er --arg owner "${set_uid:?}" --arg claim "${claim:?}" '
    select(any(.metadata.ownerReferences[]?; .controller and .kind=="StatefulSet" and .uid==$owner)) |
    select(any(.spec.volumes[]; .persistentVolumeClaim.claimName==$claim)) | .metadata.uid'
}
binding() {
  workload get pvc "$claim" -o json |
    jq -er 'select(.status.phase=="Bound") | [.metadata.uid,.spec.volumeName] | @tsv' || return 1
  lab_api get pv "$pv" -o json |
    jq -er 'select(.status.phase=="Bound") | [.metadata.uid,.spec.claimRef.uid] | @tsv'
}
old_uid=$(owned_pod_uid)
binding > "${backup:?}/binding.before"
printf '%s\n' "$old_uid" > "$backup/pod.before"
cat "$backup/binding.before"
```

The first column of the first line should match the last column of the
second. Stop if either line is missing. Record the private backup path.
Write a dated marker once. Shell noclobber prevents overwriting a prior
exercise. If the file exists, verify its origin before doing anything else.

```sh
workload exec "$pod" -- sh -ec 'umask 077; set -C; date -u > /data/persistence.txt; sync'
workload exec "$pod" -- cat /data/persistence.txt
file_hash() {
  workload exec "$pod" -- sha256sum "$1" | awk 'NF {print $1}'
}
original=$(file_hash /data/persistence.txt)
printf '%s  persistence.txt\n' "${original:?}" > "$backup/SHA256SUMS"
cat "$backup/SHA256SUMS"
```

Expect the timestamp and a 64-character SHA-256 value. Preserve both before
replacing the pod.

## Back up and restore a file

With the file idle, stream the bytes over kubectl without a TTY. Verify
the Mac copy against the in-pod digest before proceeding.

```sh
workload exec "$pod" -- cat /data/persistence.txt > "${backup:?}/persistence.txt" &&
  (cd "$backup" && shasum -a 256 -c SHA256SUMS)
```

Expect `persistence.txt: OK`. Restore to a **different name** so the
original remains available for comparison. This works again on a clean,
approved recovery volume with the same mount and a verified backup.

```sh
(cd "$backup" && shasum -a 256 -c SHA256SUMS) &&
  workload exec -i "$pod" -- sh -ec 'umask 077; set -C; cat > /data/restored.txt; sync' < "$backup/persistence.txt"
restored=$(file_hash /data/restored.txt)
[[ "${restored:?}" == "${original:?}" ]] && echo "Restore verified"
```

Require both success messages. If the restore target exists, stop and
choose an unused filename in both commands. For a checksum mismatch,
keep both copies and investigate the source, volume and transfer. Do not
replace the original. This verifies a single file. A Mac copy survives
cluster loss but still shares the laptop's failure domain. Production
backups need independent storage, retention and tested, consistent restores.

## Replace only the test pod

After a verified backup, confirm the original owned pod and binding
again. Delete only that pod with normal graceful termination. Leave the
StatefulSet, namespace, PVC and PV intact.

```sh
(cd "${backup:?}" && shasum -a 256 -c SHA256SUMS) &&
  [[ "$(owned_pod_uid)" == "${old_uid:?}" ]] &&
  binding | cmp - "${backup:?}/binding.before" &&
  workload delete pod "$pod" --timeout=120s
```

Expect `storage-demo-0` deleted. Stop if a guard fails. The controller
recreates the same ordinal and reuses the original claim.

```sh
workload wait --for=create --for=condition=Ready "pod/$pod" --timeout=180s
new_uid=$(owned_pod_uid)
[[ -n "$new_uid" && "$new_uid" != "$old_uid" ]] && echo "New pod UID"
workload get pvc "$claim" -o wide
binding | cmp - "$backup/binding.before" && echo "Original PVC and PV still Bound"
workload exec "$pod" -- cat /data/persistence.txt
current_hash=$(file_hash /data/persistence.txt)
[[ "${current_hash:?}" == "${original:?}" ]] && echo "Original file verified"
```

Require the new UID, unchanged binding, original timestamp and matching
checksum. A repeated name alone proves none of these. If verification
fails, preserve the external copy and inspect the mount and scheduling
events. Avoid a node or cluster deletion experiment.

## Stop and resume without deleting storage

```sh
workload get statefulset storage-demo -o jsonpath='{.spec.persistentVolumeClaimRetentionPolicy}{"\n"}'
workload get pvc "$claim" -o wide
```

Require both retention settings to be `Retain` and the original claim
to be Bound. If anything differs, stop. For normal downtime run

```sh
workload scale statefulset/storage-demo --current-replicas=1 --replicas=0
workload wait --for=delete "pod/$pod" --timeout=120s
workload get pvc "$claim" -o wide
```

Expect the pod to disappear while the claim remains Bound. Optionally
remove only the scaled-down controller and governing Service after
verifying their exercise labels and a successful backup.

```sh
workload get statefulset/storage-demo service/storage-demo --show-labels
```

Only if both carry `app.kubernetes.io/instance=storage-basics`, continue.

```sh
workload delete statefulset/storage-demo service/storage-demo --timeout=120s
workload get pvc "$claim" -o wide
```

To resume, verify the original claim UID and PV against the saved binding,
then repeat [provisioning](#provision-and-trace-the-claim). Read the file
and compare its hash again. Leave the claim and Mac backup intact.
Do not delete the namespace or use a blanket `delete -k` for this lab.

## Optional disposable reclaim exercises

Use a fresh, empty claim for **each** pass. These commands never target
`data-storage-demo-0`. Repeat the quota, capacity and ownership checks first.
Allow one additional pod and 256Mi. Keep the session variables until cleanup.
If interrupted or identities differ, stop and inventory objects by label.
Never substitute an existing name or edit the StorageClass.

### Observe delayed binding

Build a new PVC from the rendered template. Let the API generate a unique
name. Save the returned UID. No data is written to this scratch volume.

```sh
demo_spec() {
  workload create --dry-run=client -k "$storage" -o json |
    jq -e 'select(.kind=="StatefulSet") | .spec'
}
scratch_json=$(demo_spec | jq '{apiVersion:"v1",kind:"PersistentVolumeClaim",
  metadata:{generateName:"storage-scratch-",labels:{exercise:"storage-scratch"}},
  spec:.volumeClaimTemplates[0].spec}' | workload create -f - -o json)
scratch=$(jq -er '.metadata.name' <<<"$scratch_json")
scratch_uid=$(jq -er '.metadata.uid' <<<"$scratch_json")
workload describe pvc "${scratch:?}"
```

Expect Pending with a first-consumer event. Now run a temporary pod
derived from the same container spec. Its distinct labels exclude it
from the governing Service. It uses only this new claim.

```sh
demo_spec | jq --arg id "${scratch:?}" '{apiVersion:"v1",kind:"Pod",
  metadata:{name:$id,labels:{exercise:"storage-scratch"}},
  spec:(.template.spec + {volumes:[{name:"data",persistentVolumeClaim:{claimName:$id}}]})}' |
  workload create -f -
workload wait --for=condition=Ready "pod/$scratch" --timeout=180s
scratch_pv=$(workload get pvc "$scratch" -o json | jq -er --arg uid "${scratch_uid:?}" '
  select(.metadata.uid==$uid and .status.phase=="Bound") | .spec.volumeName')
lab_api get pv "${scratch_pv:?}"
```

Expect a new PV with reclaim policy `Delete`. Check that its claim is
`platform-lab/$scratch`. For the Delete pass continue to scratch cleanup.
For a second, separately generated pair follow the Retain pass first.

### Compare Retain on a fresh scratch PV

Only with permission to change this disposable PV, use an atomic patch
that tests the claim UID and current policy. Observe `Retain`, then reset
to `Delete` while still Bound to allow normal cleanup.

```sh
scratch_policy() {
  [[ "$scratch" == storage-scratch-* && "$scratch_pv" != "${pv:?}" ]] || return 1
  lab_api patch pv "${scratch_pv:?}" --type=json -p="$(jq -cn \
    --arg uid "${scratch_uid:?}" --arg old "$1" --arg new "$2" '[
    {op:"test",path:"/spec/claimRef/uid",value:$uid},
    {op:"test",path:"/spec/persistentVolumeReclaimPolicy",value:$old},
    {op:"replace",path:"/spec/persistentVolumeReclaimPolicy",value:$new}]')"
}
scratch_policy Delete Retain && lab_api get pv "$scratch_pv"
scratch_policy Retain Delete && lab_api get pv "$scratch_pv"
```

Changing the policy alone does not release a claim. Releasing under
`Retain` would leave a Released PV and a directory requiring operator
recovery. This rehearsal deliberately avoids leaving orphaned data.
If reset fails, preserve both objects and investigate before continuing.

### Remove only the new scratch pair

Review the generated names, label, binding and policy first. Stop unless
the pod belongs to this pass, the PVC is empty of valuable data and the
PV has returned to `Delete`. The next block **destroys scratch data**.
Only run it after explicitly authorising disposal of this new pair.

```sh
workload get "pod/${scratch:?}" "pvc/$scratch" --show-labels
lab_api get pv "${scratch_pv:?}"
```

```sh
(
  set -eu
  [[ "$scratch" == storage-scratch-* && "$scratch_pv" != "${pv:?}" ]]
  workload get pod "$scratch" -o json | jq -e --arg id "$scratch" '
    .metadata.labels.exercise=="storage-scratch" and
    any(.spec.volumes[]; .persistentVolumeClaim.claimName==$id)'
  lab_api get pv "$scratch_pv" -o json | jq -e --arg uid "${scratch_uid:?}" '
    .spec.claimRef.uid==$uid and .spec.persistentVolumeReclaimPolicy=="Delete"'
  workload delete pod "$scratch" --timeout=120s
  workload get pvc "$scratch" -o json | jq -e --arg uid "$scratch_uid" '
    .metadata.uid==$uid and .metadata.labels.exercise=="storage-scratch"'
  workload delete pvc "$scratch" --interactive --timeout=120s
)
lab_api get pv "$scratch_pv" --ignore-not-found -o name
workload get pvc "$claim" -o wide
```

Expect the new PV to disappear after asynchronous cleanup and the main
claim to stay Bound. If cleanup stalls, inspect events. Do not delete a PV
directly, remove finalizers or erase a directory.

## Troubleshooting

| Symptom | Investigation and recovery |
| --- | --- |
| No pod or PVC | `workload describe sts storage-demo` and `workload events --types=Warning` show controller or quota errors. Check namespace and admission headroom, then retry the rollout check. |
| Pending claim | Inspect `workload describe pvc "$claim"` and `workload describe pod "$pod"`. A missing consumer explains initial delay. Resolve scheduling constraints or insufficient CPU and memory before blaming storage. |
| Provisioning or mount failure | Use `lab_api -n kube-system events --types=Warning` and repeat storage discovery. Check helper errors, selected node, free disk and provisioner readiness. Keep logs private. |
| Pod Running but unready | Run `workload exec "$pod" -- id` and `workload exec "$pod" -- ls -ld /data`. Check non-root write permission and the mounted claim. Do not make the pod privileged or change system permissions. |
| Volume node affinity conflict | Compare the PV hostname with `lab_api get nodes -o wide`. Recover the original node and disk if possible. Otherwise verify a separate backup before planning a fresh volume and restore. |
| File missing or checksum mismatch | Stop writes. Compare pod ownership, claim UID, PV identity, path and saved hash. Restore to a different filename only after the Mac copy verifies. |
