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
in each new lab terminal and check the dedicated environment.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
make doctor
make status
```

Expect Docker engine `colima-project2027`, context `k3d-project2027`, three
Ready nodes, healthy system pods and local storage. Make uses the dedicated
file by default. The export also selects it for kubectl and Helm. The API
listens on `127.0.0.1:6445` and ingress uses ports 8080 and 8443 on loopback.

| Guide | Responsibility |
| --- | --- |
| [Make and Bash](docs/runbooks/infrastructure-automation.md) | Targets, safety checks, diagnostics and validation |
| [Colima](docs/runbooks/colima.md) | VM lifecycle, configuration drift and Docker connectivity |
| [K3d](docs/runbooks/k3d.md) | Cluster operations, access recovery, verification and rebuilding |
| [Health baseline](docs/architecture/kubernetes-cluster.md#initial-health-baseline) | Interpret node capacity, system usage and startup warnings |
| [Workload basics](docs/runbooks/workload-basics.md) | Run the Nginx lab and practise [quota admission](docs/runbooks/workload-basics.md#namespace-governance) and [pod scheduling](docs/runbooks/workload-basics.md#scheduling-lab) |
| [Networking and ingress](docs/runbooks/workload-basics.md#networking-and-ingress) | Trace [traffic paths](docs/architecture/kubernetes-cluster.md#trace-a-request) through pod IPs, DNS, Services and the local Traefik route |
| [Persistent storage](docs/runbooks/storage-basics.md) | Trace a [node-local volume](docs/architecture/kubernetes-cluster.md#where-local-data-lives), replace a StatefulSet pod and verify a file restore |
| [Security basics](docs/runbooks/security-basics.md) | Test a namespace reader, Pod Security Admission, traffic isolation and disposable Secrets |
| [Engineering standards](AGENTS.md) and [Git workflow](docs/git-workflow.md) | Maintenance, review and conventional commits |

## Implementation status

The local lab, Git checks and lifecycle automation are implemented. A live
rebuild on the dedicated engine, repeated startup, shutdown and resume
were verified. The previous cluster on the default engine was retired.
See the decisions on [VM isolation](docs/decisions/0001-local-platform.md),
[node topology](docs/decisions/0002-cluster-topology.md) and
[automation](docs/decisions/0003-infrastructure-automation.md).

[Continuous integration](#continuous-integration) validates the existing
Kubernetes exercises without a running cluster.
Nginx includes an HTTP route for `nginx.lab.test` on local port 8080.
The temporary network client and stateful lab each run separately.
The [security exercises](tests/kubernetes/security-basics/) use staged
manifests. Only the reader belongs in `platform-lab`. Admission and traffic
tests use a disposable `security-lab`. Use dummy data only.
All deployments are manual. Preserve any claims before namespace cleanup.

## Planned work

1. Bootstrap Argo CD once, then let it reconcile shared services and
   workloads selected by `clusters/local/`.
2. Add observability, measure resource usage and test restoring workload
   data after a rebuild.
3. Evaluate reusable components on AWS EKS with Terraform. Keep cloud
   identity, networking and cost decisions separate from the local lab.

## What belongs in Git

Keep local settings, credentials, kubeconfigs and Terraform state private.
The [ignore rules](.gitignore) cover common filenames. Use sanitized examples
such as `.env.example` and `terraform.tfvars.example` to document required
inputs. Commit `.terraform.lock.hcl` to reproduce Terraform provider selections.
Review new files before staging because Git cannot detect secrets by content.

## Continuous integration

[CI](.github/workflows/ci.yaml) runs on every push, pull requests targeting
`main` and manual runs from **Actions → CI → Run workflow**. The two
read-only jobs use no cluster credentials and deploy nothing.

| GitHub check | Local command | Scope |
| --- | --- | --- |
| YAML lint | `make validate-yaml` | Repository YAML using [our lint rules](.yamllint.yaml), including the workflow itself |
| Kubernetes schemas | `make validate-kubernetes` | Strict Kubeconform validation of [Kubernetes resources](tests/kubernetes/) only |

From the checkout root on macOS, install missing tools and check versions
against the [tested baseline](docs/runbooks/infrastructure-setup.md#1-install-tools-and-clone).
Make, Bash and Ruby with YAML and JSON support are also required.

```sh
brew install yamllint kubeconform kubernetes-cli jq
yamllint --version
kubeconform -v
kubectl version --client
make ci
```

Expect no lint errors and 16 valid resources across three summaries, with
zero errors, invalid or skipped resources. The [schema check](scripts/validate-kubernetes.sh)
derives `1.37.4` from the [K3s image](infrastructure/local/k3d-config.yaml).
It renders the two Kustomize directories first, then checks standalone
YAML including multi-document RBAC. Keep standalone resources directly
under `tests/kubernetes/` or in a direct child without a Kustomization.
Colima, K3d and GitHub workflow files are outside Kubernetes schema scope.

Internet access is required for schemas pinned to a registry commit.
Before upgrading K3s, verify the new patch's strict schemas are available
and update that commit if needed. Missing schemas fail the check. Schema
validation cannot verify admission policy or runtime behaviour. See
[review and recovery](docs/git-workflow.md#required-ci-checks).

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
Install the Git hook once per clone and run the checks. With the
[full local toolchain](docs/runbooks/infrastructure-setup.md#1-install-tools-and-clone)
installed, `make validate` includes `make ci`, script checks, the simulated
lifecycle suite and hooks.

```sh
pre-commit validate-config
pre-commit install --install-hooks
pre-commit run --all-files
```

The first setup needs network access. Pre-commit caches the tools from
[pinned upstream revisions](.pre-commit-config.yaml), including yamllint and
Gitleaks. Building Gitleaks can take a few minutes and may download Go.
The hooks need no cluster or separate installation of either scanner.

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

Empty directories are reserved for planned work. Git retains them via `.gitkeep`.

| Path | Responsibility |
| --- | --- |
| `infrastructure/local/` | Define the Colima Docker host and local K3d cluster. |
| `infrastructure/aws/` | Define AWS infrastructure for EKS with Terraform. |
| `bootstrap/` | Install the minimum components needed to start GitOps on a new cluster. |
| `clusters/local/` | Select local components, versions and environment-specific settings for Argo CD. |
| `platform/` | Maintain reusable cluster services such as ingress and certificate management. |
| `observability/` | Define metrics, logging, dashboards and alerts. |
| `applications/` | Describe how example workloads run on the platform. |
| `scripts/` | Automate repeatable setup, inspection and maintenance tasks. |
| `tests/` | Simulate infrastructure operations offline and keep manual Kubernetes exercises separate from platform services. |
| `docs/architecture/` | Explain system boundaries, dependencies and data flows. |
| `docs/decisions/` | Record significant choices, alternatives and trade-offs. |
| `docs/runbooks/` | Give operators tested steps for routine tasks and recovery. |
| `docs/troubleshooting/` | Connect observed symptoms to diagnostic checks and fixes. |
| `.github/workflows/` | Define GitHub Actions checks for proposed changes. |
