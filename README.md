# project2027

A Kubernetes home lab for practising repeatable provisioning, troubleshooting
and recovery on a 16 GB Apple Silicon Mac. The [Colima VM](docs/architecture/local-infrastructure.md)
runs Docker. [K3d](docs/architecture/kubernetes-cluster.md) runs a K3s server
and two agents on that single host. Both definitions live in
[infrastructure/local](infrastructure/local/).

## Quick start

**New checkout?** Use the [setup guide](docs/runbooks/infrastructure-setup.md)
for installation, Docker ownership checks and first provisioning.

**Existing lab?** From the repository root, select the private client file
in each new lab terminal. Run `make help` for everyday commands.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
make help
```

### Everyday commands

Choose the command for your task. Use `make help-all` for targeted CI
checks, Helm previews, advanced operations and recovery.

| Command | When to use it |
| --- | --- |
| `make preflight` | Check tools, configuration and ownership before starting the lab. |
| `make up` | Start the lab when you also authorise creating missing resources. For [resume only](docs/runbooks/infrastructure-setup.md#returning-to-a-known-cluster), use the retained cluster procedure. |
| `make status` | Inspect a running lab without repairing or restarting it. |
| `make backup` | After [approved setup](docs/runbooks/disaster-recovery.md#first-setup), capture K3s and Grafana online with matching recovery credentials. |
| `make validate` | Run the full repository checks before committing. No running cluster is needed. Review any formatter edits. |
| `make down` | Stop the cluster and its VM when finished. The cluster is retained. |

For a healthy `make status`, expect Docker engine `colima-project2027`,
context `k3d-project2027`, three Ready nodes, healthy system pods and
local storage. Make uses the dedicated
file by default. The export also selects it for kubectl and Helm. The API
listens on `127.0.0.1:6445` and ingress uses ports 8080 and 8443 on loopback.

### Guides

| Guide | Responsibility |
| --- | --- |
| [Infrastructure setup](docs/runbooks/infrastructure-setup.md) | Install tools and build the complete lab in order |
| [Make and Bash](docs/runbooks/infrastructure-automation.md) | Targets, safety checks, diagnostics and validation |
| [Colima](docs/runbooks/colima.md) | VM lifecycle, configuration drift and Docker connectivity |
| [K3d](docs/runbooks/k3d.md) | Cluster operations, access recovery, verification and rebuilding |
| [Argo CD](docs/runbooks/argocd.md) | Bootstrap GitOps, inspect Nginx auto-sync and pause or recover delivery |
| [Health baseline](docs/architecture/kubernetes-cluster.md#initial-health-baseline) | Interpret node capacity, system usage and startup warnings |
| [Monitoring](docs/runbooks/monitoring.md) | Metrics, dashboards, alerts, logs, traces, incidents and capacity |
| [TLS](docs/runbooks/tls.md) | Private CA, certificate renewal, trust and recovery |
| [Security events](docs/runbooks/security-events.md) | Opt-in K3s auditing and the single-node Falco pilot, which cannot cover all three nodes independently |
| [Workload basics](docs/runbooks/workload-basics.md) | Run the Nginx lab and practise [quota admission](docs/runbooks/workload-basics.md#namespace-governance) and [pod scheduling](docs/runbooks/workload-basics.md#scheduling-lab) |
| [Networking and ingress](docs/runbooks/workload-basics.md#networking-and-ingress) | Trace [traffic paths](docs/architecture/kubernetes-cluster.md#trace-a-request) through pod IPs, DNS, Services and the local Traefik route |
| [Backup and recovery](docs/runbooks/disaster-recovery.md) | Encrypted host snapshots, isolated restore checks, retention preview and recovery scenarios |
| [Persistent storage](docs/runbooks/storage-basics.md) | Trace a [node-local volume](docs/architecture/kubernetes-cluster.md#where-local-data-lives), replace a StatefulSet pod and verify a file restore |
| [Security basics](docs/runbooks/security-basics.md) | Test a namespace reader, Pod Security Admission, traffic isolation and disposable Secrets |
| [Production readiness](docs/runbooks/security-basics.md#private-production-readiness-review) | Run `make production-readiness` for a private K3s CIS 2.0 review and evidence report on the completed lab. |
| [Engineering standards](AGENTS.md) and [Git workflow](docs/git-workflow.md) | Maintenance, review and conventional commits |

## How the parts fit together

Each component keeps its settings, operator-applied setup and delivery
policy in separate places because different identities own them. Start with
the row for the component you want to change. The linked name opens its runbook.

| Component | Namespace | Delivery | Settings | Applied by the operator | Check |
| --- | --- | --- | --- | --- | --- |
| [Argo CD](docs/runbooks/argocd.md) | argocd | Helm, by the operator | [bootstrap/argocd](bootstrap/argocd/) | [Namespace](environments/local/namespaces/argocd/) | `make argocd-status` |
| [Nginx](docs/runbooks/argocd.md#verify-auto-sync) | platform-lab | [Auto-sync](environments/local/applications/nginx.yaml) | [applications/nginx](applications/nginx/) | [Namespace and quota](environments/local/namespaces/platform-lab/), [access](environments/local/access.yaml) | `make argocd-verify` |
| [Prometheus, Alertmanager and Grafana](docs/runbooks/monitoring.md) | monitoring | [Auto-sync](environments/local/applications/monitoring.yaml) | [Prometheus](observability/prometheus/), [Grafana](observability/grafana/) | [Namespace and access](environments/local/monitoring/) | `make monitoring-status` |
| [Loki and Alloy](docs/runbooks/monitoring.md#centralised-logging) | logging | Auto-sync, [Loki](environments/local/applications/loki.yaml) then [Alloy](environments/local/applications/alloy.yaml) | [Loki](observability/loki/), [Alloy](observability/alloy/) | [Namespace, access and network](environments/local/logging/) | `make logging-status` |
| [Tempo](docs/runbooks/monitoring.md#distributed-tracing) | monitoring | [Auto-sync](environments/local/applications/tempo.yaml) | [observability/tempo](observability/tempo/) | [Monitoring access](environments/local/monitoring/) | `make tracing-status` |
| [Falco pilot and audit reader](docs/runbooks/security-events.md) | logging | [Manual sync](environments/local/applications/security-events.yaml) | [observability/security](observability/security/) | [K3s audit policy](platform/audit/) | `make security-status` |
| [Sealed Secrets](docs/runbooks/security-basics.md#sealed-secrets) | sealed-secrets | [Auto-sync](environments/local/applications/sealed-secrets.yaml) | [platform/sealed-secrets](platform/sealed-secrets/) | [Namespace and access](environments/local/sealed-secrets/) | `make sealed-secrets-status` |
| [cert-manager](docs/runbooks/tls.md) | cert-manager | [Manual sync](environments/local/applications/cert-manager.yaml) | [platform/cert-manager](platform/cert-manager/) | [Namespace, access and issuer](environments/local/cert-manager/) | `make certificate-status` |
| [HTTPS certificates](docs/runbooks/tls.md#bootstrap-and-sync) | monitoring, argocd | [Manual sync](environments/local/applications/lab-certificates.yaml) | [Certificates](environments/local/cert-manager/certificates/) | Issuer above | `make verify-https` |
| [Traefik](docs/runbooks/monitoring.md#distributed-tracing) | kube-system | K3s | [traefik.yaml](environments/local/traefik.yaml) | The same file | `make status` |

[AppProjects](environments/local/projects/) limit what each Application may
deploy. Paths in the Settings column are read live by Argo CD unless the
Delivery column says otherwise. Plan a reviewed handover before moving them.

## Implementation status

The local lab, Git checks and lifecycle automation are implemented. A live
rebuild on the dedicated engine, repeated startup, shutdown and resume
were verified. The previous cluster on the default engine was retired.
See the decisions on [VM isolation](docs/decisions/0001-local-platform.md),
[node topology](docs/decisions/0002-cluster-topology.md) and
[automation](docs/decisions/0003-infrastructure-automation.md).

[Continuous integration](#continuous-integration) validates the existing
application manifests, namespace policies and exercises without a live cluster.
[Helm](#helm-packaging) bootstraps Argo CD in its own namespace.
The [GitOps decision](docs/decisions/0004-local-gitops.md) describes how
Argo CD tracks [Nginx](applications/nginx/) on protected `main`. For Nginx, only the
Deployment, Service and Ingress sync automatically. The operator manages
[platform-lab and its resource policies](environments/local/namespaces/platform-lab/)
independently. Existing five-resource installations must start the
[ownership handover](docs/runbooks/argocd.md#move-an-existing-nginx-application)
**before merging the path change**. See [continuous delivery](#continuous-delivery)
for drift correction and recovery.
Changes to the Application itself require [explicit registration](docs/runbooks/argocd.md#register-the-project-and-application).
Open [Argo CD on this Mac](https://argocd.localhost:8443) whenever the lab
is running. Follow the [one-time TLS setup](docs/runbooks/argocd.md#local-dashboard-and-repository-access)
before signing in. Traefik routes the dashboard through the existing
loopback port. Use `make argocd-status` to inspect the installation.
`make argocd-dashboard` starts a fallback tunnel only for troubleshooting.
Nginx includes an HTTP route for `nginx.lab.test` on local port 8080.
The temporary network client and stateful lab each run separately.
Run [`make rbac-audit`](docs/runbooks/security-basics.md#workload-identity-audit)
on the complete lab to inspect identities and verify effective access.
`make validate` checks declared bindings, permissions and rendered token
settings offline with respect to Kubernetes.
Use [`make pod-security`](docs/runbooks/security-basics.md#platform-pod-security)
to inspect live containers and preview admission without saving labels.
CI checks the pinned policies, rendered workloads and node agent exceptions.

See the [network isolation checks](docs/runbooks/security-basics.md#platform-network-isolation)
for allowed traffic, negative tests and recovery. `make validate` checks
the policies in standard manifests and pinned chart renders.

The [security exercises](tests/kubernetes/security-basics/) use staged
manifests. Only the reader belongs in `platform-lab`. Admission and traffic
tests use a disposable `security-lab`. Use dummy data only.
The other learning exercises remain manual. Preserve any claims before namespace cleanup.

[Sealed Secrets](docs/runbooks/security-basics.md#sealed-secrets) runs as a
dedicated Argo CD Application. Use `make validate-secrets` offline and
`make sealed-secrets-status` on the lab. Run [`make credentials-status`](docs/runbooks/security-basics.md#verify-operator-credentials)
after setup or recovery to check logins, Secret consistency and TLS expiry. Keep private keys and recovery
copies outside Git. Monitoring syncs the encrypted Traefik verifier
for Prometheus and Alertmanager. Recover keys and local login files before
registering monitoring on a rebuilt cluster.

[Vulnerability management](docs/runbooks/security-basics.md#vulnerability-management)
covers the Trivy gate, ARM64 image inventory, database freshness and the
[initial findings](docs/runbooks/security-basics.md#initial-arm64-baseline).

## Local TLS

[Certificate setup and recovery](docs/runbooks/tls.md) covers cert-manager
v1.22.0, the private lab CA and four HTTPS endpoints. After bootstrap run
`make certificate-status` and `make verify-https`. Use project-specific
trust. Existing browser pins may need review.

## Local monitoring

For [centralised logging](docs/runbooks/monitoring.md#centralised-logging),
register Loki before Alloy, then run `make logging-status`. Select **Loki**
in [Grafana Explore](https://grafana.localhost:8443/explore). The logging
namespace has no external endpoint. A single 5Gi claim holds 72h of logs
subject to ingestion, disk capacity and compaction delay.

Follow [distributed tracing](docs/runbooks/monitoring.md#distributed-tracing)
to register [Tempo](environments/local/applications/tempo.yaml) and enable
the existing Traefik controller last. Check `make tracing-status` and open
**Explore → Tempo** to follow ingress spans into matching Loki access logs.

[Bootstrap and recovery](docs/runbooks/monitoring.md) covers first installation,
login, checks and upgrades. The [monitoring Application](environments/local/applications/monitoring.yaml)
pins **kube-prometheus-stack 96.14.0** (Operator 0.96.0). It renders one chart
with [stack values](observability/prometheus/values.yaml) followed by
[Grafana values](observability/grafana/values.yaml). Edit Grafana settings
and [project dashboards](observability/grafana/dashboards/) together.
The [monitoring resources](observability/prometheus/resources/) include
the dashboard ConfigMap. Grafana upgrades with the stack.

For an existing single-file installation, [pause monitoring before merging
the layout change](docs/runbooks/monitoring.md#move-to-separate-grafana-values).
Routine changes follow protected main. Automatic sync and self-healing are
on. Pruning is off. Operators separately review
CRDs, namespace access and private credentials.

```text
Mac browser → loopback 8443 → K3d → Traefik TLS → ClusterIP Services
Pod logs → Alloy per node → Loki ← Grafana Explore
K3s audit → server Alloy → Loki ruler → local Alertmanager
Single Falco pilot → node Alloy → Loki
Traefik → Alloy OTLP Service → Tempo ← Grafana Explore
Grafana → Prometheus → Alertmanager (local routing, external delivery disabled)
               ↓ scrape every 30s
API server · kubelets/cAdvisor · Node Exporter · kube-state-metrics · platform pods
```

| Local URL | Access |
| --- | --- |
| [Grafana](https://grafana.localhost:8443/) | Grafana login as admin, anonymous access disabled |
| [Prometheus](https://prometheus.localhost:8443/) | Traefik BasicAuth as observer |
| [Alertmanager](https://alertmanager.localhost:8443/) | Same middleware and observer credentials |

The Mac resolves these names to loopback. Verify the local TLS certificate
before trusting it. The [runbook](docs/runbooks/monitoring.md#private-access)
uses explicit certificate trust and local credentials outside Git.
For a stale Grafana login use the [admin recovery procedure](docs/runbooks/monitoring.md#recover-grafana-access)
to keep the database, bootstrap Secret and local client credentials aligned.

Start with the [platform overview](https://grafana.localhost:8443/d/project2027-platform).
Use its seven upstream links to investigate a node, namespace, workload or
scrape problem. The [dashboard runbook](docs/runbooks/monitoring.md#grafana-dashboards)
explains filters, missing series, Git provisioning and recovery.

Open [Service reliability](https://grafana.localhost:8443/d/project2027-slo)
to compare Grafana and Prometheus backend availability, five-second latency
and rolling 24h error budgets. Check coverage first. A sleeping Mac or low
traffic can leave the verdict unknown. See the [SLO runbook](docs/runbooks/monitoring.md#service-reliability).

Prometheus stores time series and evaluates rules. The Operator reconciles
its configuration and StatefulSets. ServiceMonitors select Services and
their endpoints. PodMonitors select Argo CD, Traefik, Loki, Alloy, Tempo,
Sealed Secrets, cert-manager and the optional security collectors'
metrics ports directly. Definitions must be in monitoring with
`release: monitoring`. Node Exporter measures each Linux node, kubelets
report container usage, and kube-state-metrics reports Kubernetes object
state. In Grafana Explore, compare `count by (job) (up)` with
`sum by (job) (up)` to distinguish discovery from availability. Compare
`kube_deployment_spec_replicas` with `kube_deployment_status_replicas_available`
to find a workload shortfall. See the [verified PromQL guide](docs/runbooks/monitoring.md#verify-collection)
for recorded metrics, resource ratios, restart counters, latency percentiles
and scrape costs.

Monitoring requests 430m CPU and 1104Mi including reloaders and proxies.
Loki and the shared Alloy collectors add 205m CPU and 544Mi across three nodes.
The audit reader and Falco pilot together request another 120m CPU and 304Mi.
After their manual sync, run `make security-status` before the private
readiness review. See [Security events](https://grafana.localhost:8443/d/project2027-security).
Tempo requests 75m CPU and 256Mi with a 5Gi claim and 72h retention.
All nodes share **one** 4 CPU,
8 GiB VM. Prometheus has a 5Gi claim and expires blocks at 3d or 3GB,
leaving room for the WAL and compaction. Grafana keeps SQLite on 1Gi.
Claims survive normal workload replacement. Node loss or deletion of
local-path claims can destroy data. Back up separately.

Use `make monitoring-alerts` to compare pending and firing alerts with
Alertmanager routing, silences and inhibition. See the
[alerting runbook](docs/runbooks/monitoring.md#alerting) before changing
rules or staging a routing Secret. Slack and email remain inactive.

For [incident triage](docs/runbooks/monitoring.md#incident-response) and
[capacity planning](docs/runbooks/monitoring.md#capacity-planning), start with
the platform overview. Check log delivery separately from scrape health.
`make tracing-status` requires a registered Tempo backend and real traffic.

Run `make monitoring-status` for both revisions, component readiness, PVCs
and URLs. Use `make monitoring-targets` to find failed scrapes and check the
Alertmanager connection and Grafana data sources. Check selectors and ports for missing jobs.
For pod failures inspect `make monitoring-diagnose` and check pressure with
`make monitoring-resources`. Review [resource efficiency](docs/runbooks/monitoring.md#review-resource-efficiency)
and [verify retention](docs/runbooks/monitoring.md#verify-loki-retention) after the window elapses.
Before upgrading, back up all four stores, check CRD compatibility,
run `make validate` and follow the
[upgrade and recovery sequence](docs/runbooks/monitoring.md#upgrade-and-recover).

## Planned work

1. Approve independent backup storage and rehearse recovery on an isolated replacement.
2. Connect approved notification destinations and test restoring data after a rebuild.
3. Evaluate reusable components on AWS EKS with Terraform. Keep cloud
   identity, networking and cost decisions separate from the local lab.

## Continuous delivery

GitHub Actions checks the PR without cluster credentials. After both required
checks pass and the PR merges, Argo CD polls protected `main`, renders
`applications/nginx` with Kustomize and compares that desired state with
the live objects in `platform-lab`. Helm owns Argo CD. Only Argo CD deploys
Nginx. The operator applies the [Application policy](environments/local/applications/nginx.yaml)
[after review and merge](docs/runbooks/argocd.md#activate-auto-sync).
Merging the policy alone cannot change a running Application.

| Situation | Nginx behaviour after activation |
| --- | --- |
| Merged workload change | Automated sync applies differences. A README edit can advance the compared SHA without a deployment. |
| Live drift at the same SHA | Self-healing restores Git-owned fields. A working Deployment can be Healthy and OutOfSync simultaneously. |
| Failed operation | Up to three retries after 5, 10 and 20 seconds. Inspect the failure before retrying. Another Application claiming the same resource blocks sync. |
| Manifest removed | Automatic pruning and `allowEmpty` are off. `Prune=false` also blocks ordinary manual pruning. Investigate extras instead of forcing deletion. |
| Application deletion | Separate from pruning. Keep the Application free of cascade finalizers. A cascading delete can destroy children. Keep namespaces, PVCs, databases and shared services outside this Application. See [resource protection](docs/runbooks/argocd.md#resource-protection). |

Run these from the repository root after [setup](docs/runbooks/infrastructure-setup.md).

```sh
make argocd-status
git fetch origin main
make argocd-diff
make argocd-verify REVISION="$(git rev-parse origin/main)"
make argocd-diagnose
```

Expect Ready components, no workload diff, Synced, Healthy and two Ready
replicas. Verification checks a snapshot. Allow up to three minutes for Git
polling, then check the operation SHA and automated flag for a real delivery.
For failed syncs, inspect conditions, events and endpoints. Check repository
access, ownership and permissions [before retrying](docs/runbooks/argocd.md#upgrade-and-troubleshoot).
During an incident [pause automatic operations](docs/runbooks/argocd.md#pause-and-resume)
with `enabled: false`, check for an active operation and revert the bad
change through a reviewed PR. Review the diff before resuming and
[verify recovery](docs/runbooks/argocd.md#verify-auto-sync). A bootstrap
rollback also requires reapplying the reviewed policy.

## What belongs in Git

Keep local settings, credentials, kubeconfigs and Terraform state private.
The [ignore rules](.gitignore) cover common filenames. Use sanitized examples
such as `.env.example` and `terraform.tfvars.example` to document required
inputs. Commit `.terraform.lock.hcl` to reproduce Terraform provider selections.
Review new files before staging because Git cannot detect secrets by content.

## Continuous integration

[CI](.github/workflows/ci.yaml) runs on every push, pull requests targeting
`main`, Mondays at 05:23 UTC and manual runs from **Actions → CI → Run workflow**. The two
read-only jobs use no cluster credentials and deploy nothing.

| GitHub check | Local command | Scope |
| --- | --- | --- |
| YAML lint | `make check-secrets`, `make validate-yaml` | Kubernetes credential policy, redacted Gitleaks history scan in CI and repository YAML using [our lint rules](.yamllint.yaml), including the workflow itself |
| Kubernetes schemas | `make validate-manifests` | Check applications, namespace policies, [manual exercises](tests/kubernetes/), the bootstrap chart, version-matched CRD schemas, RBAC, monitoring routes, rules, logging, tracing, pilot scope and offline readiness tests |

On PRs, weekly and manual runs, **Kubernetes schemas** runs
`make validate-security`. The manifest checks include offline readiness
tests and Nginx rollout, resource and probe checks. Live reports stay on
the operator Mac. Trivy scans the same renders, repository and image digests.
See the
[gate and reports](docs/runbooks/security-basics.md#security-gate-and-reports).

From the checkout root on macOS, install missing tools and check versions
against the [tested baseline](docs/runbooks/infrastructure-setup.md#1-install-tools-and-clone).
Make, Bash and Ruby with YAML and JSON support are also required.
Read [Helm setup](#install-and-validate) before replacing a shared client.

```sh
brew install yamllint kubeconform kubernetes-cli jq
yamllint --version
kubeconform -v
kubectl version --client
make install-helm
make install-trivy
make ci
```

Expect every Kubeconform summary to report zero invalid, error and skipped
resources, each Prometheus rule check and test to report `SUCCESS`, and a
Helm skip until the first application chart is added. The output prints
current resource, dashboard, query and rule counts.
The [manifest validator](scripts/validate-manifests.sh)
derives `1.37.4` from the [K3s image](infrastructure/local/k3d-config.yaml).
It renders Kustomizations in `applications/*/` and `tests/kubernetes/*/`.
It checks plain YAML in `environments/local/namespaces/*/` and standalone
exercises, including multi-document RBAC. Keep standalone exercises directly
under `tests/kubernetes/` or in a direct child without a Kustomization.
Colima, K3d and GitHub workflow files are outside Kubernetes schema scope.

Internet access is required for schemas pinned to a registry commit.
Before upgrading K3s, verify the new patch's strict schemas are available
and update that commit if needed. Missing schemas fail the check. Schema
validation cannot verify admission policy or runtime behaviour. See
[review and recovery](docs/git-workflow.md#required-ci-checks).

## Helm packaging

Choose one package format per application. [Nginx](applications/nginx/)
uses Kustomize. Run `kubectl kustomize applications/nginx` to see the three
objects Argo CD compares. Review the [shared policies](environments/local/namespaces/platform-lab/)
separately. K3s supplies the shared Traefik controller. Each application
owns its route to its own Service.

Helm targets skip Kustomize directories. The [Argo CD release](bootstrap/argocd/) has a separate bootstrap
lifecycle. Storage, networking and security exercises stay under
[`tests/kubernetes/`](tests/kubernetes/). K3s owns Traefik and both CRD releases
through its [Helm controller](docs/architecture/kubernetes-cluster.md#packaged-services-and-storage).
Never change those releases with the Helm client.

### Install and validate

Use one `helm` on PATH for Terminal, Make and release operations.
The [Helm CLI script](scripts/helm-cli.sh) pins [Helm 4.3.3](https://github.com/helm/helm/releases/tag/v4.3.3)
for [Kubernetes 1.37](https://helm.sh/docs/topics/version_skew/).
From the checkout root in zsh, inspect the existing installation.

```sh
type -a helm
```

No result is normal on a fresh Mac. On Apple Silicon, `make install-helm`
installs into `/usr/local/bin/helm` or replaces a standalone binary there.
This affects other projects. Check their Helm version and plugin requirements
first. For a Homebrew or other package-managed client, use its manager to
obtain the pinned version and avoid installing another copy. Stop if multiple
paths appear and resolve ownership before upgrading.

```sh
make install-helm
type -a helm
helm version --short
make validate-helm
make render-helm
```

The installer checks the downloaded archive against its pinned SHA-256
and verifies the extracted version before installing. Only the system
directory and binary installation may prompt for administrator access.
Run Make as your own user. An existing matching client is reused. After
verifying `/usr/local/bin/helm`, the installer removes only a byte-identical
old project cache binary for this version. Helm settings, plugins and releases
stay in place. For a rollback, reinstall the previous verified release in
the same location. Validation requires the version pinned in this checkout.

Routine checks never install Helm. A missing or mismatched binary stops
`make preflight` and Helm validation. GitHub Actions runs the installer separately in its temporary
tools directory on Linux AMD64.

Expect `v4.3.3` with build metadata. With no charts both targets report
the skip and render no YAML. With charts, validation requires strict lint,
renders locally with CRDs and checks the stream against the same pinned
schemas as standard manifests. Rendering prints YAML to stdout. Keep
rendered output private and out of Git. On checksum failure stop and verify
the published archive before retrying. For client upgrades review Kubernetes
compatibility and update the version and both hashes together.

### Package layout and overrides

For Helm, use one `applications/<release>/` directory per independently managed
application. The directory name supplies the release name and dedicated
local namespace. Use a reviewed upstream chart where suitable. Pin it
as an exact dependency in `Chart.yaml` when packaging with a parent chart.
Only add custom templates for requirements the upstream chart cannot meet.

- `Chart.yaml` records package metadata and exact dependency versions.
  After an intentional dependency change, run `helm dependency update "$chart"`
  in the selected chart below and review and commit `Chart.lock`. Routine
  validation uses `helm dependency build` with that lock. Downloaded
  dependency archives stay out of Git. Charts without dependencies need no lock.
- `values.yaml` supplies defaults when needed. Commit local overrides in
  `values-local.yaml` beside it. The local file wins on matching keys.
  Use the same files for lint, rendering and the Application. Never
  commit credentials or use an ad hoc override to change resource ownership.

### Deliver a Helm application

Argo CD is the only workload writer. Register a new chart as a
[reviewed Application](docs/runbooks/argocd.md#ownership-and-recovery) with
manual sync first. Do not run `helm install`, `helm upgrade` or
`helm rollback` against an application. Helm directly manages only the
[Argo CD bootstrap release](bootstrap/argocd/).

## Local validation

Use an EditorConfig-aware editor to apply the [formatting rules](.editorconfig).
Run the following from the repository root. If `pre-commit --version` already
reports 4.7.0, skip the Python setup. Otherwise, use Python 3.11 or newer
and keep the environment outside the checkout.

```sh
python3 -m venv "$HOME/.venvs/project2027"
source "$HOME/.venvs/project2027/bin/activate"
python -m pip install pre-commit==4.7.0
```

Activate that environment in new shells when using the virtual environment.
Install and test the Git hook once per clone.

```sh
pre-commit validate-config
pre-commit install --install-hooks
pre-commit run --all-files
```

The first setup needs network access. Pre-commit caches the tools from
[pinned upstream revisions](.pre-commit-config.yaml), including yamllint and
Gitleaks. Building Gitleaks can take a few minutes and may download Go.
The hooks need no cluster or separate installation of either scanner.

With the [full local toolchain](docs/runbooks/infrastructure-setup.md#1-install-tools-and-clone)
installed, run `make validate` before committing. It includes `make ci`,
script checks, simulated lifecycle tests and hooks. The Yamllint hook
reports a skip here because the CI step already linted the checkout.
It still runs on commit. Use `make ci` alone to reproduce just the
[GitHub checks](#continuous-integration).

Before committing, review new files and stage only the intended changes.
Run `pre-commit run` to check the staged snapshot. The installed hook runs
again on commit. If a formatter changes a file, review `git diff`, re-stage
the intended fixes and rerun the checks.

`--all-files` selects tracked files, including staged additions. **Gitleaks
always scans the staged diff**, even with that flag. To inspect working
files including untracked content, use the standalone Gitleaks CLI
(`gitleaks dir --redact .`, tested with 8.30.1) if installed. Neither
command audits the full commit history.

See the [check and repair guide](docs/git-workflow.md#diagnose-a-failed-check)
for individual commands, YAML scope and common failures.

## Directory responsibilities

Create a directory with its first real file. `infrastructure/aws/` is the
only reserved placeholder, for the [planned](#planned-work) EKS evaluation.

| Path | Responsibility |
| --- | --- |
| `infrastructure/local/` | Define the Colima Docker host and local K3d cluster. |
| `infrastructure/aws/` | Reserved for AWS infrastructure for EKS with Terraform. |
| `bootstrap/` | Install the minimum components needed to start GitOps on a new cluster. |
| [`environments/local/`](environments/local/) | Hold what the operator applies to the local cluster: namespaces, access, network policy, AppProjects and Applications. |
| `platform/` | Configure shared services: cert-manager, Sealed Secrets and K3s API auditing. |
| `observability/` | Configure metrics, logs, traces, discovery, traffic policy and TLS routes. |
| `applications/` | Package workloads with Kustomize or [Helm](#helm-packaging), including their Service and Ingress. |
| `scripts/` | Automate repeatable setup, inspection and maintenance tasks. |
| `tests/` | Simulate infrastructure operations offline and keep manual Kubernetes exercises separate from platform services. |
| `docs/architecture/` | Explain system boundaries, dependencies and data flows. |
| `docs/decisions/` | Record significant choices, alternatives and trade-offs. |
| `docs/runbooks/` | Give operators tested steps for routine tasks, troubleshooting and recovery. |
| `.github/workflows/` | Define GitHub Actions checks for proposed changes. |
