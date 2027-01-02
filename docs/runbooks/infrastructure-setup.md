# Set up the local infrastructure

After logging, tracing and an isolated recovery test, follow the optional
[security events procedure](security-events.md) for the approved audit
restart, manual one-node Falco pilot and private dashboard checks.
Review the failure alerts before rolling out monitoring without sensors.

Use this guide for a fresh checkout or a retained lab. Run commands on an
Apple Silicon Mac in one zsh terminal, one step at a time. Stop on unexpected
output. The VM shares four CPUs and 8 GiB RAM across all nodes. Allow for
a 100 GiB runtime disk, a separate root disk and sufficient host memory.

Already installed? Start with [engine inventory](#2-identify-the-owner).
For the rationale see [Colima](../architecture/local-infrastructure.md)
and [K3s on K3d](../architecture/kubernetes-cluster.md).
To follow the code while setting up, start with the
[Make targets](../../Makefile) and [trace the startup checks](infrastructure-automation.md#what-the-automation-checks).

## 1. Install tools and clone

Run `uname -m` and `df -h "$HOME"` to confirm `arm64` and available storage.
`xcode-select -p` should print a developer directory. If missing, run
`xcode-select --install`, complete the installer and check again. This
provides Git and Make. First installation and image pulls need internet.

If `brew --version` fails, review the [Homebrew installer](https://brew.sh/)
and run these commands to install Homebrew and enable it for this session.
Follow the installer instructions to load it in future terminals.

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv)"
brew --version
```

Install only missing tools. Docker CLI uses Colima's daemon. Docker Desktop,
AWS credentials and a separate Kubernetes distribution are unnecessary.

```sh
brew install colima docker k3d kubernetes-cli jq yamllint kubeconform shellcheck shfmt
command -v lsof
ruby -ryaml -rjson -e 'puts RUBY_VERSION'
python3 --version
```

Expect an lsof path, a Ruby version with working YAML and JSON parsers,
and Python 3.11+ for the hook environment. If needed, `brew install ruby`
and `export PATH="$(brew --prefix ruby)/bin:$PATH"` provide Ruby in this
shell. Use `brew install python` for a missing Python. Repeat the checks.
Optional standalone scans use `brew install gitleaks`.

Skip cloning if already in the project. Otherwise, from the desired parent
directory, fetch the project, enter it and confirm the two inputs exist.

```sh
git clone https://github.com/taiwoakinbolaji/project2027.git
cd project2027
ls infrastructure/local/colima.yaml infrastructure/local/k3d-config.yaml
```

Install the [pinned Git hooks](../../README.md#local-validation) once per
clone. Follow [Helm client setup](../../README.md#install-and-validate)
to install or verify the single client on PATH. Installation uses `curl`,
`shasum`, `tar` and internet access. Install the [verified checkout-local Trivy CLI](security-basics.md#vulnerability-management)
before validation. Reserve at least 5 GiB of free Mac disk for the tool,
database, cache and temporary layers. No VM changes are required.

```sh
make install-trivy
make help
make validate
```

Expect `Verified Trivy 0.77.0 (macOS-ARM64)`, the everyday command list
and a [full local suite](infrastructure-automation.md#validation-scope)
including a fresh database check, ARM64 scans and `.local/security.json`.
Use `make help-all` to find the individual setup and recovery commands
used below. Both help commands only print instructions.
Validation downloads pinned schemas without connecting to a cluster.
First hook setup may download dependencies.
Review `git status --short` for local formatter edits.

Homebrew supplies current packages. Compare `make preflight` output in step 3
with this tested baseline before provisioning. Review flags and the
[K3s compatibility decision](../architecture/kubernetes-cluster.md#release-selection)
when upgrading. The cluster YAML pins the K3s image independently.

| Component | Tested versions |
| --- | --- |
| Host utilities | GNU Make 3.81, Bash 3.2.57, Ruby 2.6.10, jq 1.7.1 |
| Runtime and clients | Colima 0.10.3, Docker CLI 29.0.1, K3d 5.9.0, kubectl 1.38.0, Helm 4.3.3 |
| Quality checks | ShellCheck 0.12.0, shfmt 3.15.0, yamllint 1.38.0, Kubeconform 0.8.0, pre-commit 4.7.0 |

## 2. Identify the owner

Keep any custom `COLIMA_HOME` exported as the same absolute directory.
Record the current selections before changing your shell. Run the last
query for each known local Docker context, including Docker Desktop if
present. Inspect names and endpoints before contacting an engine.

```sh
colima list
docker context ls
docker context show
kubectl config get-contexts
docker --context colima ps -a --filter name=k3d-project2027
docker --context colima-project2027 ps -a --filter name=k3d-project2027
```

The first four commands identify VMs, Docker sockets and client contexts.
Only query contexts that exist. A new Mac may have no Colima contexts.
The final queries include stopped nodes. Docker context `colima` belongs
to profile `default`. Docker context `default` can point to Docker Desktop.
Only `colima-project2027` is the intended engine.

| Finding | Next step |
| --- | --- |
| No prior lab or conflicting objects | Continue with first setup. |
| Existing dedicated VM | Inspect [managed settings](colima.md#configuration-drift). Preserve its configuration. |
| Existing dedicated cluster | Use the retained cluster path in step 3. |
| Matching resources on another engine, unexplained client entry or unreachable possible owner | Pause creation. Follow [ownership recovery](k3d.md#wrong-engine-or-duplicate-cluster). |

## 3. Select access and provision

`make` defaults to `$HOME/.kube/project2027.yaml`. Plain kubectl and Helm
normally use `$HOME/.kube/config`, which may reference an older cluster.
In a new lab terminal select the dedicated file for all three. Keep it
outside Git. A custom single file is supported. A colon-separated list
is ambiguous for writes and is refused.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
make preflight
```

Expect tool versions including the pinned Helm client and its path, valid
YAML and the intended client path. For a Helm mismatch, check
[`type -a helm` and installation ownership](../../README.md#install-and-validate)
before upgrading. Preflight never installs software. A missing
or stopped VM limits preflight to local checks. A running VM must have
matching settings and [verified Docker connectivity](colima.md#verify-docker-connectivity).
Resolve drift, occupied ports or owner conflicts first.

### First provisioning

After authorising local provisioning, run these in order.

```sh
make infra-up
make preflight
make cluster-create
```

The first command initialises a missing profile from the repository YAML,
starts it and checks Docker. The next confirms the socket, guest ports and
empty cluster inventory. Creation downloads the pinned image, starts one
server and two agents, registers access and waits for readiness.

### Returning to a known cluster

After preflight, choose one path.

| Situation | Action and expected result |
| --- | --- |
| Cluster already running | Continue to step 4 to check health. |
| Resume only | Run `make infra-up`, then `make cluster-start`. The VM starts if needed. Startup fails if the cluster is missing. Investigate ownership before creating anything. |
| Creation also authorised | Run `make up`. It reuses running resources, resumes stopped ones and provisions missing ones. |

See the [target reference](infrastructure-automation.md#target-reference)
for state transitions. For manual setup use the [VM steps](colima.md)
followed by the [K3d procedure](k3d.md) instead of repeating creation.

## 4. Verify and recover

Run `make status`. Expect the dedicated engine, a live and ready API, three
Ready nodes without pressure, healthy controllers, pods and `local-path`.
Compare [resource measurements](k3d.md#inspect-node-resources-and-metrics)
with the [initial baseline](../architecture/kubernetes-cluster.md#initial-health-baseline)
before adding workloads. Complete the
[Service, ingress and network probes](k3d.md#verify-readiness-and-ingress).
If the API points to port 6443 or authentication fails, check
[client selection](k3d.md#missing-kubernetes-context) before provisioning.

Before bootstrapping namespaces review [Pod security](security-basics.md#platform-pod-security).
Fresh installs use the versioned labels in Git. For existing namespaces
use the phased procedure there before reapplying any bootstrap manifests.

To reproduce GitOps on a healthy cluster, follow the [Argo CD runbook](argocd.md)
through installation, [local dashboard TLS](argocd.md#local-dashboard-and-repository-access),
access review, paused registration and [activation](argocd.md#activate-auto-sync)
of Nginx auto-sync and self-healing. Existing installations also require
that activation step after a policy merge. Finish with
[revision and health verification](argocd.md#verify-auto-sync).
Use [the local environment](../../environments/local/) for registration.
The development, staging and production directories are reserved for future use.
On a rebuilt cluster restore the dashboard TLS Secret from the protected
local files. A normal stop and resume preserves it.
`make up` provisions the cluster only. After onboarding, use Argo CD as
the sole writer of the [Nginx workload](../../applications/nginx/).
Operators [prepare the namespace and policies](argocd.md#prepare-namespace-governance)
independently. For the previous layout follow the
[handover](argocd.md#move-an-existing-nginx-application) before merging. The manual
[workload exercises](workload-basics.md) require a separate ownership review.
Capture fresh resource measurements before deploying the exercise.
Use only the dedicated `platform-lab`. Check [scheduling capacity](workload-basics.md#check-capacity-before-a-taint)
again before the optional node exercise.
For the [networking lesson](workload-basics.md#networking-and-ingress),
confirm the existing loopback bindings and check quota before starting
the separate diagnostic pod. Keep the current K3d cluster and DNS settings.
The [storage lesson](storage-basics.md) reuses the namespace and policies
without requiring Nginx. Check for existing claims first. Its normal
cleanup retains data. Neither provisioning nor validation deploys a lab.
For [security basics](security-basics.md), check effective RBAC before
granting Pod reads in `platform-lab`. Reserve a fresh `security-lab` for
admission and packet filtering. Never relabel a shared namespace.

With downtime approval, `make down` stops K3d before its VM and preserves
the cluster. Resume using step 3. Closing this terminal discards its
client override. For failures see [automation diagnostics](infrastructure-automation.md#diagnose-a-failed-target).
For loss of infrastructure use the [backup and rebuild procedure](k3d.md#backup-and-rebuild).
Git restores definitions. Workload data requires separate backups.

Review the [network dependency matrix](../architecture/kubernetes-cluster.md#network-isolation-and-required-flows)
before extending the platform. After bootstrap, [verify fresh connections](security-basics.md#platform-network-isolation)
and keep the operator-owned logging policies ahead of the collectors.
[Verify Grafana egress](security-basics.md#verify-grafana-egress) after
all three data sources exist. The temporary client is optional.

## 5. Bootstrap monitoring

After verifying Argo CD and Nginx, follow the [monitoring runbook](monitoring.md)
from protected main. Install the matching Operator CRDs before registering
monitoring. After namespace creation bootstrap Sealed Secrets and
[cert-manager and the four HTTPS identities](tls.md#installation) before
monitoring sync. Restore the CA on rebuild. Check `make certificate-status`
before syncing monitoring and `make verify-https` afterwards. Never bulk-apply the Applications directory.
The monitoring Application loads both [stack](../../observability/prometheus/values.yaml)
and [Grafana](../../observability/grafana/values.yaml) settings. Install Grafana
only through this Application. For an existing installation with one values
file, follow the [one-time handover](monitoring.md#move-to-separate-grafana-values)
before merging the layout change.
Verify both Applications and the private routes after any rebuild.
Verify `make monitoring-targets` and [check operator credentials](security-basics.md#verify-operator-credentials)
with `make credentials-status`. [Back up the operator files](security-basics.md#protect-the-operator-files)
separately from sealing keys. Restore operator files before first use and sealing keys before controller startup.
For Grafana credential drift follow [admin recovery](monitoring.md#recover-grafana-access).
Allow five minutes of scraping, then [check target coverage](monitoring.md#start-with-coverage)
before interpreting rates. Use a full 15 minutes for the longer examples.
Sign in to [Grafana](https://grafana.localhost:8443/) and
[verify the dashboard folders, data source and filters](monitoring.md#grafana-dashboards).
Argo CD provisions the dashboards during setup. Skip manual imports.
Check [service reliability](monitoring.md#service-reliability) for both
backends. A fresh cluster needs a full day of continuous scrapes and
sufficient requests. Missing daily results during warm-up are expected.
Run `make monitoring-alerts` and verify Watchdog reaches the heartbeat
receiver. See [alerting](monitoring.md#alerting) for the one-time Secret
prerequisite on existing installations and before future routing merges.

### Install the sealing controller

With the monitoring namespace Active, follow [Sealed Secrets](security-basics.md#sealed-secrets).
Install its CRD and scoped access first. Recover existing keys before registering
the Application on a replacement cluster. Verify certificate access and controller
health before admitting any encrypted credentials. Never discard the existing
protected monitoring files when rebuilding. Check the additional scrape with
`make monitoring-targets`.

## 6. Collect container logs

Follow [centralised logging](monitoring.md#centralised-logging) from main.
Review privileged host mounts, install the namespace boundary, prepare each
node with `make logging-init` and verify Loki before registering Alloy.
Use `make logging-status` and Grafana Explore to check fresh logs.
Include the logging volume in the backup plan before any cluster rebuild.
Run `make monitoring-targets` again for all 29 targets including Sealed Secrets and the Grafana
connections to Prometheus and Loki. Capture a [retention baseline](monitoring.md#verify-loki-retention)
and compare the same interval after the retention and deletion delays.

## 7. Trace real ingress requests

Use [distributed tracing](monitoring.md#distributed-tracing) after logging.
Verify monitoring has installed the Tempo policy. Review the scoped writer
and logging traffic changes, register Tempo, then enable K3s Traefik tracing
last. Plan for rolling collectors and ingress, and a brief Grafana outage on
an existing installation. Run `make tracing-status`, `make monitoring-targets`
and `make logging-status`. Expect a recent trace, 30 up targets including cert-manager and Sealed Secrets, three healthy
data sources and continued log ingestion. Preserve the fourth claim on rebuild.

### Protect the completed lab

After all four claims, the sealing registry and lab CA are ready, complete
[backup setup](disaster-recovery.md#first-setup). Install the pinned
Restic client, review `make backup-inventory` and obtain approval before
initialization. For an existing repository use `make backup-status`.
Create and verify a snapshot, then run `make restore-test`. This checks
files in isolation. A full rebuild needs separate authorization. The
LaunchAgent stays disabled until explicitly enabled.

### Verify security events before assessing readiness

For the approved pilot follow [security events](security-events.md) in
order. On a retained cluster begin with `make audit-status` and inspect
the existing Application before considering installation. Do not repeat
the one-time enable or create steps on a running pilot. Verify
`make security-status` and `make monitoring-targets`. Expect nine healthy
Applications and 32 up targets. A deliberately omitted pilot will leave a
coverage gap in the assessment. The review never installs it.

## 8. Establish an operational baseline

From the same checkout run the [read-only assessment](monitoring.md#incident-response).
Compare with [capacity planning](monitoring.md#capacity-planning) after initial
ingestion and again under representative load. Check missing targets and
unregistered Applications before interpreting an empty panel. Capture a
fresh local baseline after changing hosts. No additional controllers, test
workloads or external receivers are needed.

On a fully bootstrapped cluster run `make rbac-audit` from the repository root.
Expect the [workload identity audit](security-basics.md#workload-identity-audit)
to pass its required and denied access checks. Review sensitive grants even
when it succeeds. Preserve the operator kubeconfig and existing recovery
paths. No additional installation or grants are required for this step.

Run `make pod-security` to compare the effective settings with the
[namespace decisions](security-basics.md#policy-and-compatibility).
Expect compatibility warnings for Node Exporter, Alloy and, when installed,
the root-only audit reader and Falco pilot.

Finish with the [private production readiness review](security-basics.md#private-production-readiness-review).
From the root in the same terminal, run `make validate` for current local
scan evidence, then `make production-readiness`. Expect a private report
directory. No extra scanner, host mount, CI credential or controller is
required. Keep the evidence off Git and check the decision before proposing
any changes. Running the assessment has no deployment step.
