# project2027

A Kubernetes home lab for learning how to build, operate and recover a platform
using production engineering practices. The first target is a repeatable local
cluster on an Apple M3 MacBook with 16 GB of memory. A later phase will explore
which parts of that design transfer to Amazon EKS.

## Current status

**Implemented** — Repository layout, Git ignore rules, [engineering standards](AGENTS.md),
[Git workflow](docs/git-workflow.md), pull request template and local validation.
Empty directories contain only a `.gitkeep` file so Git retains them.

**Planned** — Cluster creation, bootstrapping, GitOps, CI, shared services,
observability, workloads and AWS infrastructure. This repository does not yet
provision a cluster, run checks in GitHub Actions or deploy anything.

## What belongs in Git

Keep local settings, credentials, kubeconfigs and Terraform state private.
The [ignore rules](.gitignore) cover common filenames. Use sanitized examples
such as `.env.example` and `terraform.tfvars.example` to document required
inputs. Commit `.terraform.lock.hcl` to reproduce Terraform provider selections.
Review new files before staging because Git cannot detect secrets by content.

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
Install the Git hook once per clone and run the checks.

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

## Planned architecture

1. **Create the cluster.** Colima provides a Linux VM and Docker runtime on
   macOS. k3d runs K3s nodes as Docker containers. Start small, verify that
   images support Linux ARM64 and measure memory use before adding services.
2. **Establish GitOps.** A minimal bootstrap step installs Argo CD and points
   it at `clusters/local/`. That directory selects the shared components and
   workloads for the local cluster. Once Argo CD takes ownership of a resource,
   bootstrap should no longer manage it.
3. **Change the platform through Git.** GitHub hosts the desired state. GitHub
   Actions checks proposed changes before merge. Argo CD reads the approved
   revision and reconciles the cluster. This keeps cluster credentials out of
   routine CI checks.
4. **Extend to AWS.** Terraform will manage AWS infrastructure, including EKS.
   Keep cloud networking, identity and cost decisions separate from the local
   lab. Evaluate shared components on EKS individually.

## Directory responsibilities

These boundaries describe where future work belongs.

| Path | Responsibility |
| --- | --- |
| `infrastructure/local/` | Define how to create and tear down the local k3d cluster on Colima and Docker. |
| `infrastructure/aws/` | Define AWS infrastructure for EKS with Terraform. |
| `bootstrap/` | Install the minimum components needed to start GitOps on a new cluster. |
| `clusters/local/` | Select local components, versions and environment-specific settings for Argo CD. |
| `platform/` | Maintain reusable cluster services such as ingress and certificate management. |
| `observability/` | Define metrics, logging, dashboards and alerts. |
| `applications/` | Describe how example workloads run on the platform. |
| `scripts/` | Automate repeatable setup, inspection and maintenance tasks. |
| `tests/` | Verify configuration and cluster behaviour, including recovery after a rebuild. |
| `docs/architecture/` | Explain system boundaries, dependencies and data flows. |
| `docs/decisions/` | Record significant choices, alternatives and trade-offs. |
| `docs/runbooks/` | Give operators tested steps for routine tasks and recovery. |
| `docs/troubleshooting/` | Connect observed symptoms to diagnostic checks and fixes. |
| `.github/workflows/` | Define GitHub Actions checks for proposed changes. |

## Implementation roadmap

| Phase | Completion criterion | Status |
| --- | --- | --- |
| 1. Foundation | The layout, Git standards and local validation checks are in place. | Implemented |
| 2. Local cluster | Create, verify, remove and recreate a small ARM64-compatible cluster using documented steps. | Planned |
| 3. Validation and GitOps | Check changes in CI and demonstrate Argo CD reconciling an approved Git change locally. | Planned |
| 4. Services and workloads | Add one component at a time, measure resource use and verify a sample workload through its telemetry. | Planned |
| 5. Recovery | Rebuild the lab from Git and test the recovery runbook. | Planned |
| 6. AWS | Review cost and access controls, then validate an EKS environment and its teardown. | Planned |
