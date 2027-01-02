# Local security events

## Change boundary and recovery

Run from the checkout root in a dedicated macOS zsh session with the
[existing lab](infrastructure-setup.md), project Keychain items, TLS inputs
and verified recovery repository. No cluster replacement. Changes to the
single server interrupt API access and may interrupt local workloads. Allow
a maintenance window including a second restart for rollback. Preserve
the node container, its volumes, prior Git revision, operator inputs and
a tested snapshot. Never print audit lines. Metadata includes identities,
addresses, request URLs and potentially exec arguments. Keep credentials
out of command arguments, labels and URLs.

```sh
set -eo pipefail
set +x
umask 077
export KUBECONFIG="$HOME/.kube/project2027.yaml"
export DOCKER_CONTEXT=colima-project2027
make status
make audit-validate
```

Require the project context, loopback API and all three Ready nodes.
The server needs the existing Docker volumes at /var/log and
/var/lib/rancher/k3s. The policy lives on the data volume. Its drop-in
belongs to the retained server container. Reinstall it on a clean rebuild
after approval. This is a one-time opt-in. No existing config may be
overwritten. During an approved outage only, run the following.

```sh
make backup
make backup-verify
make restore-test
make audit-enable CONFIRM=project2027
make audit-status
```

The policy uses Metadata and None, omits request receipt and records long
watches at response start. The JSON batch backend rotates at 20 MB, keeping
three backups for at most three days at rotation. The active file can span
longer. Monitor disk usage and batch drops. Rotation settings alone cannot
establish lossless collection.

**Rollback only with approval.** If readiness fails inspect status without
dumping logs, verify the same Docker context and container, then run
`make audit-rollback CONFIRM=project2027`. This moves only the exact
reviewed drop-in out of the load path and restarts the same server.
Retain the disabled copy, policy and protected log volume for review.
If a partial install left files behind, stop and verify hashes and
ownership before any repair. Never remove the data volume. Check
`make status`, `kubectl get nodes`, `kubectl -n argocd get applications`
and `make monitoring-targets`. If still unhealthy follow the
[recovery runbook](disaster-recovery.md). Close this shell to restore
the previous context selections.

## Pilot boundary

The local ARM64 guest uses one shared Linux 6.8 kernel with BTF, BPF
syscalls, BPF events and JIT enabled. The unprivileged BPF setting is 2.
An individual k3d container sees only a subset of process and container
metadata. BTF availability does not prove attachment or accurate
attribution. Do not scale the pilot to every node. The same kernel
could emit multiple observations and other nodes may lack attribution.
The K3s CRI socket has node-level authority even through a read-only
mount. The single selected agent uses the existing socket and no Docker
socket. Only the server reader needs UID 0 to read the audit file.
The Falco process also starts as root with an explicit capability list.
No privileged mode, host PID, host network or Kubernetes API token.
Review security exceptions and resource budgets before syncing.

## Install the collectors after approval

Use the same terminal, context and root. Complete [logging](monitoring.md#install-and-verify-logging)
and [tracing](monitoring.md#install-tracing) first. Verify audit status.
Read [ADR 0009](../decisions/0009-security-events.md) before approving
the [manual Application](../../environments/local/applications/security-events.yaml).
The pinned server reader requests 20m CPU and 48 MiB with 200m and 192 MiB
limits. Falco requests 100m and 256 MiB with 750m and 768 MiB limits.
Inspect VM headroom and verify the selected node actually runs Nginx.

```sh
make validate-events
make validate-logging
make validate-monitoring
make validate
kubectl top nodes
kubectl -n platform-lab get pods -o wide
kubectl apply --dry-run=server -f environments/local/logging/network.yaml
kubectl apply --dry-run=server -k observability/security -o name
```

Expect two single-node DaemonSets, two tokenless accounts and two
ConfigMaps. Review Restricted warnings for UID 0 and literal host paths.
Falco drops all capabilities before adding BPF, PERFMON, SYS_RESOURCE
and SYS_PTRACE. Run the exact engine against the in-image stable rules,
plugin and overrides, without host mounts, capabilities or networking.

```sh
image=$(kubectl kustomize observability/security | ruby -ryaml -e '
  puts YAML.load_stream(STDIN.read).find { |o| o["kind"]=="DaemonSet" &&
    o["metadata"]["name"]=="falco-pilot" }.dig("spec","template","spec","containers",0,"image")')
COPYFILE_DISABLE=1 tar -C observability/security -cf - falco.yaml rules.yaml |
  docker run -i --rm --network none --read-only --tmpfs /etc/project:rw,noexec,nosuid,size=1m \
    --cap-drop ALL --security-opt no-new-privileges --entrypoint sh "$image" \
    -ec 'tar xf - -C /etc/project; falco -c /etc/project/falco.yaml --dry-run'
```

Require successful rule validation. Missing host proc during this check
is expected. Review source changes and all 25 output overrides when
upgrading. Bump the matching Pod template config-version annotation
when changing files in a generated ConfigMap. Names stay stable with
pruning disabled. No host capture occurs in dry-run mode.

Operator policies precede the workload sync. The existing Alloy, Loki
and monitoring Applications follow reviewed main. Loki restarts can
interrupt ingestion. Retain the PVC and previous Git revision. For a
new install run the following after approval and green CI. A pilot may
use an explicitly reviewed branch SHA before promotion. Never apply the
workload manifests directly. The operation field requests a manual Argo CD
sync at that exact SHA without pruning. It is not stored as an auto-sync
setting. For subsequent updates use the same operation with kubectl patch
on the existing Application after checking its identity and diff.

```sh
kubectl apply -f environments/local/logging/network.yaml
revision=$(git rev-parse HEAD)
kubectl create --dry-run=client -f environments/local/applications/security-events.yaml -o json |
  jq --arg rev "$revision" '.spec.source.targetRevision=$rev | .operation={sync:{revision:$rev,prune:false}}' |
  kubectl create -f -
kubectl -n argocd get app security-events
kubectl -n argocd wait app/security-events --for=jsonpath='{.status.operationState.phase}'=Succeeded --timeout=180s
kubectl -n logging rollout status ds/audit-reader --timeout=180s
kubectl -n logging rollout status ds/falco-pilot --timeout=180s
```

After promotion check that origin/main contains the approved pilot and
the intended monitoring revisions. Restore the declared main tracking
policy with a manual sync at the reviewed merge commit. Wait for the
logging and monitoring Applications and the first two scrapes.

```sh
git fetch origin main
revision=$(git rev-parse origin/main)
kubectl -n argocd patch application security-events --type merge \
  -p "$(jq -nc --arg rev "$revision" '{spec:{source:{targetRevision:"main"}},operation:{sync:{revision:$rev,prune:false}}}')"
kubectl -n argocd get applications
make monitoring-targets
make security-status
kubectl -n logging top pods
```

## Investigation

`make security-status` checks the manual Application, both live templates
against the repository's Pod and account checks, the two active scrapes,
dashboard expressions, recent audit records and Falco heartbeats. It
requires healthy evaluations for the five Loki and two Prometheus rules.
Review active alerts separately. Successful evaluation alone cannot
confirm delivery. Run the [private assessment](security-basics.md#private-production-readiness-review)
after changes to capture launch limits, actual container exceptions,
access reviews, kernel counters and recent attributed notices.

Open **Security events** in authenticated Grafana. Query only selected
fields. Stream labels are cluster and source. The Falco pipeline reads
only current pilot CRI files and rebuilds lines with rule, priority,
namespace and pod. The audit reader keeps verb, resource, subresource,
namespace, status, group and stage. It excludes actor names, request URI,
object name and bodies. The retained raw file is privileged evidence.
The Loki tenant has 72-hour retention and no public route. Its authorized
clients and Grafana users share trust. A workload capable of writing to
Loki can forge records. Protect operator and GitOps access.

```logql
{cluster="project2027",source="k8s_audit"} |= "code=403 "
{cluster="project2027",source="falco"} != "metrics snapshot" | logfmt
```

* Critical runtime events require immediate owner review. Upstream rules
  cover sensitive reads, interactive shells, new executables and runtime
  behavior. The project adds static application write and UID transitions,
  noninteractive shells and an identity utility signal. Investigate
  deployments, diagnostic sessions and package maintenance as possible
  explanations. Unknown namespace means missing attribution.
* For denials and cluster RBAC changes compare time, stage and verb with
  reviewed changes and authorization checks. Escalate unexpected activity.
  Use approved private evidence access for attribution. Never paste raw
  records or grant broad access to diagnose an alert.
* For absent telemetry check the two DaemonSets, actual file permissions,
  scrape status, kernel drops, Loki capacity and both sides of the policies.
  The Loki ruler evaluates under the single tenant and forwards to
  lab-alertmanager on 9093. Inspect `make monitoring-alerts` for local
  routing. No external notification is configured. A failed Loki instance
  cannot evaluate its own absence.
* After manual test approval use `make security-test CONFIRM=project2027`.
  It runs only id inside the selected existing Nginx workload, checks the
  attributed runtime signal and looks for fresh namespace exec activity
  with status 101 during the test. Avoid concurrent exec sessions. The
  filtered audit stream cannot correlate a specific request ID. Wait
  two minutes between attempts. A missing or duplicate signal fails the
  check. No file writes, simulated exploits or automated response.

For rollback first record current evidence. With separate approval revert
logging and monitoring values in Git, manually sync a reviewed safe pilot
revision, then roll back operator policy after checking dependencies.
Disabling an Application alone leaves DaemonSets running. To retire the
pilot, review an explicit bounded removal of its owned resources with the
operator before removing registration. Preserve independent policies,
positions, claims, log files and access. Verify ingestion, traces, TLS,
all active scrapes and application health after recovery.

## Pilot evidence on 2 January 2027

On ARM64 K3s v1.37.4+k3s1 with containerd 2.3.8-k3s1 and Linux
6.8.0-117-generic, the encrypted backup, repository check and isolated
database restore passed before the in-place restart. All three nodes
returned Ready. The server loaded all seven audit flags. File modes were
0700 for the directory and 0600 for the active file. Sampled events were
Metadata only. No forced rotation or rollback was performed.

The one-agent pilot loaded modern BPF and container plugin 0.7.6. One
approved id invocation produced a single identity rule event with the
correct namespace, pod and container. Loki recorded both exec stages
with status 101. Dashboard counts measure records, so a streaming request
may contribute twice. Secret watches were present. A five-minute search
found no request URI, user agent or body field names in the audit stream.
An initial UID rule also flagged routine setup, prompting a target UID
check. The pilot reported zero kernel drops in the initial sample.
Falco used 20m CPU and 54 MiB, the reader 11m and 48 MiB in one sample.
These are observations under light load, not sizing guarantees.

The probe reported unavailable time-of-check/time-of-use mitigation
tracepoints for connect, creat, open, openat and openat2. Treat file and
network arguments as potentially unreliable. Keep the existing mount and
capability limits. No production coverage claim follows from the exec
test. Critical activity was not deliberately induced. Verify the dashboard,
current log streams and local delivery again after each rollout.

### Post-merge verification of PR 40

Revision `988d26d` passed CI. All nine Applications were Synced and
Healthy and all 32 Prometheus targets were up. The corrected rule yielded
one attributed Notice for the Nginx identity check with no critical UID
alert. `make security-test CONFIRM=project2027` matched the exec and
runtime records in Loki. No duplicate Notice appeared in the two-minute
sample. This covers one agent only. All 14 deployed panel queries succeeded.
The RBAC panel returned no series during a window with no matching writes.
No request URI, user agent, body keys, original output fields or command
line keys matched a five-minute search of the two streams.

Three expected Forbidden reads of the Nginx Deployment under the default
platform-lab service account triggered `RepeatedAPIForbidden`. The existing
local Alertmanager reported the active `platform-warning` receiver.
At 03:35 UTC the rule had cleared and the alert was absent without
intervention. All five Loki and two Prometheus rules evaluated successfully
and were inactive. No external message was tested. No role, credential or
workload change is necessary for this test.

For an approved repeat, first check the previous five minutes for unrelated
denials. Use the project shell above. Expect `no` from the access review
and three Forbidden responses. Stop if the identity has read access.

```sh
limited=(--as=system:serviceaccount:platform-lab:default
  --as-group=system:authenticated --as-group=system:serviceaccounts
  --as-group=system:serviceaccounts:platform-lab -n platform-lab)
(
  decision=$(kubectl "${limited[@]}" auth can-i get deployment/nginx) || [[ $decision == no ]] || exit 1
  [[ $decision == no ]] || exit 1
  for attempt in 1 2 3; do
    if result=$(kubectl "${limited[@]}" get deployment nginx -o name 2>&1); then exit 1; fi
    [[ $result == *Forbidden* ]] || exit 1
    echo "Expected denial $attempt"
  done
)
make monitoring-alerts
```

Recheck after the next 30-second evaluation and after the five-minute
window expires. If delivery fails, compare the dashboard denial count,
ruler health and the paired NetworkPolicies on TCP 9093. Avoid repeating
the requests while investigating. Verify `make security-status` and
`make monitoring-targets` once scraping and alert evaluation settle.
