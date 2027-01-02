# Git workflow

Follow the [engineering standards](../AGENTS.md) and complete the
[local validation setup](#local-validation) once per clone.

## Branches and reviews

Keep `main` ready to use. Start one short-lived branch per reviewable change.
Use `<type>/<short-kebab-case-description>`, for example
`feat/local-cluster`, `fix/yaml-indentation` or `docs/recovery-guide`.

From a clean working tree, update the local base and create your branch.

```sh
git status --short --branch
git switch main
git pull --ff-only origin main
git switch -c chore/local-validation
```

If you already have edits on `main`, inspect them and create the topic branch
from your current checkout before pulling. Avoid discarding existing work.

1. Make one focused change and update related documentation.
2. Review `git diff` and read untracked files separately. Stage named paths
   with `git add -- <path>` or select hunks with `git add -p`.
3. Run `pre-commit run`, inspect `git diff --cached` and run
   `git diff --cached --check`. Review and re-stage any automatic fixes.
4. Run `make validate` and any change-specific tests before committing
   locally with the format below. Review formatter edits and rerun checks.
5. Push the topic branch when ready and open a pull request against `main`.
   Complete the [review template](../.github/pull_request_template.md).
   Include evidence and a rollback plan. Use a conventional title so a
   squash merge can retain the change's intent.

## Local validation

Use an EditorConfig-aware editor to apply the [formatting rules](../.editorconfig).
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
[pinned upstream revisions](../.pre-commit-config.yaml), including yamllint and
Gitleaks. Building Gitleaks can take a few minutes and may download Go.
The hooks need no cluster or separate installation of either scanner.

With the [full local toolchain](runbooks/infrastructure-setup.md#1-install-tools-and-clone)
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

See the [check and repair guide](#diagnose-a-failed-check)
for individual commands, YAML scope and common failures.

## What belongs in Git

Keep local settings, credentials, kubeconfigs and Terraform state private.
The [ignore rules](../.gitignore) cover common filenames. Use sanitized examples
such as `.env.example` and `terraform.tfvars.example` to document required
inputs. Commit `.terraform.lock.hcl` to reproduce Terraform provider selections.
Review new files before staging because Git cannot detect secrets by content.

## Continuous integration

[CI](../.github/workflows/ci.yaml) runs on every push, pull requests targeting
`main`, Mondays at 05:23 UTC and manual runs from **Actions → CI → Run workflow**. The two
read-only jobs use no cluster credentials and deploy nothing.

| GitHub check | Local command | Scope |
| --- | --- | --- |
| YAML lint | `make check-secrets`, `make validate-docs`, `make validate-yaml` | Kubernetes credential policy, documentation links and Make targets, redacted Gitleaks history scan in CI and repository YAML using [our lint rules](../.yamllint.yaml), including the workflow itself |
| Kubernetes schemas | `make validate-manifests` | Check applications, namespace policies, [manual exercises](../tests/kubernetes/), the bootstrap chart, version-matched CRD schemas, RBAC, monitoring routes, rules, logging, tracing, pilot scope and offline readiness tests |

On PRs, weekly and manual runs, **Kubernetes schemas** runs
`make validate-security`. The manifest checks include offline readiness
tests and Nginx rollout, resource and probe checks. Live reports stay on
the operator Mac. Trivy scans the same renders, repository and image digests.
See the [gate and reports](runbooks/vulnerability-management.md#security-gate-and-reports).

From the checkout root on macOS, install missing tools and check versions
against the [tested baseline](runbooks/infrastructure-setup.md#1-install-tools-and-clone).
Make, Bash and Ruby with YAML and JSON support are also required.
Read [Helm setup](runbooks/helm.md#install-and-validate) before replacing a shared client.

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
The [shared validator settings](../scripts/validate/shared.sh)
derive `1.37.4` from the [K3s image](../infrastructure/local/k3d-config.yaml).
The [workload validator](../scripts/validate/workloads.sh)
renders Kustomizations in `applications/*/` and `tests/kubernetes/*/`.
It checks plain YAML in `environments/local/{argocd,platform-lab}/` and standalone
exercises, including multi-document RBAC. Keep standalone exercises directly
under `tests/kubernetes/` or in a direct child without a Kustomization.
Colima, K3d and GitHub workflow files are outside Kubernetes schema scope.

Internet access is required for schemas pinned to a registry commit.
Before upgrading K3s, verify the new patch's strict schemas are available
and update that commit if needed. Missing schemas fail the check. Schema
validation cannot verify admission policy or runtime behaviour. See
[review and recovery](#required-ci-checks).

## Required CI checks

Changes in `applications/nginx/` can deploy automatically
when merged to `main`. Review `kubectl kustomize applications/nginx`
before approval. Expect only a Deployment, Service and Ingress. When moving
the watched path, [pin the old revision](runbooks/migrations.md#move-an-existing-nginx-application)
before merge. Review [namespace governance](../environments/local/platform-lab/)
independently because it affects all pods in the namespace. Check [convergence](runbooks/argocd.md#verify-auto-sync)
after merge. Changes under `environments/local/` still need operator registration.

Wait for **YAML lint** and **Kubernetes schemas** on the latest pull
request revision before merging. A push and an open PR can generate two
runs. Inspect the PR run in Checks, including its merge result. For a
failure, open the failing step, reproduce with the matching
[Make target](#continuous-integration), fix the source and
push again. Inspect `kubectl kustomize applications/nginx`
for fields supplied at render time. For schema fetch errors, check network
access and the pinned version and registry before retrying. Never skip
missing schemas.

On PRs the **Kubernetes schemas** check includes the
[Trivy gate](runbooks/vulnerability-management.md#security-gate-and-reports). A green
branch push alone does not exercise it. Inspect the proposed merge report,
including advisory findings and any exception evidence. Use **Actions → CI →
Run workflow** to repeat a full assessment or investigate Monday's run.

**Temporary database limit.** The gate normally rejects a vulnerability
database older than 48 hours. Trivy [stopped publishing](https://github.com/aquasecurity/trivy-db/issues/731)
on 31 December 2026, so the [scanner](../scripts/trivy.rb) accepts seven
days until 8 January 2027 UTC and then returns to 48 hours by itself. While
it relies on an older database the job summary prints a warning, because
vulnerabilities published since then are not covered. Revert this change and
rerun the scan as soon as publishing resumes. If it has not resumed by
8 January, review the risk again before extending the date.

To reproduce protection after both jobs have run, open repository
**Settings → Branches**. Protect `main`, require a pull request and both
status checks from GitHub Actions, and require an up-to-date branch.
Keep force pushes and deletion disabled. Verify the next PR lists both
checks as required. Repository settings live outside Git. When renaming
a check, publish its replacement first, update the requirement and then
retire the old job. For rollback, restore the previous working workflow
through a PR and keep required job names available throughout.

## Conventional Commits

Use `<type>(<optional-scope>): <imperative summary>`. Omit the parentheses
when there is no scope. Keep the subject concise and omit the final period.
After a blank line, explain motivation and trade-offs when useful.

| Type | Use | Example |
| --- | --- | --- |
| `feat` | New capability | `feat(local): add cluster creation command` |
| `fix` | Behaviour correction | `fix(bootstrap): wait for controller readiness` |
| `docs` | Documentation | `docs: explain local validation` |
| `test` | Test coverage | `test(local): check cluster recovery` |
| `refactor` | Internal change with unchanged behaviour | `refactor(scripts): share context checks` |
| `chore` | Maintenance or tooling | `chore(git): pin validation hooks` |

For an incompatible change, add `!` before the colon and explain the migration
in a `BREAKING CHANGE:` footer, for example

```text
feat(local)!: rename the cluster context

BREAKING CHANGE: Update scripts that refer to the previous context name.
```

## Diagnose a failed check

The **YAML lint** job also scans fetched Git history using Gitleaks with
redaction. Run `gitleaks git --redact --no-banner --log-opts=--all .` for the
same check on local refs. Treat findings as sensitive. Never paste raw diffs,
decrypted credentials or private keys into a ticket or change Git history
without approval. Automated matching cannot prove an absence of leaks.

Run one check with `pre-commit run <hook-id> --all-files`. For a staged secret
finding use `pre-commit run gitleaks`. Keep sensitive output out of reviews.

| Hook | What it checks and why | How to resolve a failure |
| --- | --- | --- |
| `check-yaml` | Parses every YAML document, including streams separated by `---`, to catch invalid input early. | Check indentation, missing colons and unquoted special characters near the reported line. |
| `check-json` | Parses JSON and rejects duplicate keys to prevent ambiguous configuration. | Remove duplicate keys, comments and trailing commas. Use double quotes for keys and strings. |
| `trailing-whitespace` | Removes spaces and tabs at line ends to reduce diff noise. | Review the rewrite. Use a backslash for intentional Markdown hard breaks. |
| `end-of-file-fixer` | Gives non-empty text files one final newline for consistent diffs. | Review the rewrite, then re-stage the file. Empty markers stay empty. |
| `check-merge-conflict` | Looks for leftover conflict markers even outside a merge. | Resolve both sides, remove the markers and retest the combined content. |
| `check-added-large-files` | Checks every selected file against 1 MiB to limit repository growth. | Unstage generated output with `git restore --staged -- <path>`. Store large artefacts separately and document how to obtain them. |
| `yamllint` | Checks structure and style, including duplicate keys and ambiguous boolean values. | Use two spaces, keep lists consistent and use `true` or `false` for booleans. Quote strings such as `"yes"`. |
| `secret-manifests` | Rejects Kubernetes Secret objects, generators and unapproved encrypted templates. | Keep credentials outside Git. Follow [strict sealing](runbooks/sealed-secrets.md). |
| `gitleaks` | Scans the staged Git diff for likely secrets and redacts values in reports. | Unstage the affected file, remove the credential and use a safe reference. Revoke or rotate any exposed secret immediately. Re-stage only sanitised content and rerun the scan. |

For automatic fixes, inspect `git diff` and stage only the intended edits.
If a file was partially staged, use `git add -p` to avoid including other work.
Rerun the failed hook and then the full set. If setup fails before a hook
starts, check network access and retry `pre-commit install-hooks`.

## Documentation links

`make validate-docs` checks relative links and heading anchors in Markdown,
plus document paths and Make targets named by alerts, scripts and runbooks.
It works offline and does not contact external sites. A failure prints the
file, line and missing path, heading or target. Update every reference when you move or rename a heading,
because alert `runbook_url` values reach operators during an incident.

## YAML scope

The YAML checks cover plain manifests and Helm values files. A leading
`---` is optional. Lists may use either common Kubernetes indentation style
consistently. Lines over 120 characters produce advisory warnings, with
exceptions for unbreakable values such as image digests.

Reserve directories named `templates/` for unrendered Helm templates. Both
YAML checks skip those directories because Go template expressions can be
invalid YAML before rendering. Keep plain YAML elsewhere. Other checks still
apply. The [local checks](runbooks/infrastructure-automation.md#validation-scope)
also validate the K3d schema and render the Nginx application and storage exercise.
`make validate` runs Yamllint once through `make validate-yaml`, so its
pre-commit summary marks that hook as skipped. Standalone pre-commit runs
and commits still lint selected YAML files.
The required Kubernetes schemas job includes [Helm validation](runbooks/helm.md).
It also runs `make validate-argocd` against the CRDs in the pinned bootstrap
chart. Review [GitOps ownership](runbooks/argocd.md#ownership-and-recovery)
before changing the project or application. CI has no deployment credentials.
For a chart failure, run `make validate-helm` and inspect the affected
render locally. Resolve missing locks or schemas before merging.
[Kubernetes API validation](labs/workload-basics.md#validate-without-deploying)
is a separate manual check.

For [monitoring](runbooks/monitoring.md), run `make validate-monitoring`
for the rendered stack, matching CRDs, access, routes and promtool checks.
Use `make validate-logging` for the logging charts, policies, storage and
native Loki and Alloy configuration checks. Review privileged bootstrap
changes separately from auto-synced values.
