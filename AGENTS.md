# Engineering standards

These rules apply throughout the repository. The README describes the current
implementation and the roadmap. Planned work requires its own request.

## Work in small increments

- Read the relevant files and check `git status` before editing. Preserve
  existing changes and keep unrelated cleanup out of the diff.
- Define one observable outcome for each change. Implement the smallest
  complete step, verify it and document the result before expanding scope.
- Keep environment choices under `environments/`, reusable services under
  `platform/` or `observability/`, and infrastructure under `infrastructure/`.
  Give each resource a single owner to prevent conflicting updates.
- Keep operating procedures in `docs/runbooks/`, exercises in `docs/labs/` and
  dated measurements in `docs/records/`. Give each runbook one component or task.
- Prefer clear, repeatable commands. Make automation safe to rerun and fail
  clearly when a prerequisite is missing. Remove a directory's `.gitkeep`
  when its first real tracked file is added.

## Maintain a simple repository

- Keep one authoritative source for each setting, piece of logic and
  operational procedure. Reuse shared functions and link to the owning
  runbook. Extend existing documentation before adding another file on
  the same subject.
- Avoid unnecessary files, dependencies and placeholder content. When
  replacing an implementation, check references, consumers and recovery
  needs before removing obsolete files in the same change.
- Preserve tests, decisions, useful troubleshooting and explanations that
  help engineers learn. Retain unclear files and flag them for review.
- Use Make as the operator interface. Keep `make help` focused on setup,
  daily operations and `make validate`. Put targeted checks, previews and
  recovery in `make help-all`. Group destructive actions separately.
  Keep compatibility aliases out of help and delegate to the primary target.
- Keep `make preflight` for local environment readiness. Repository checks
  belong in `make validate` and must work without a running cluster.
- Treat changes to `applications/nginx/` as deployment changes. Review the
  rendered Deployment, Service and Ingress before merging. Operators manage
  `environments/local/platform-lab/` and `environments/local/argocd/`
  separately. Keep manual labs in `tests/kubernetes/`.
  Keep Argo CD as the sole workload writer. Require explicit approval to
  expand auto-sync, enable self-healing or allow pruning.
- Give each script one clear responsibility. Extend the existing owner
  before adding a script. Share validation logic across local and CI checks.
  Keep offline validators in `scripts/validate/`. Scripts that use the running
  lab source `scripts/live.sh`. Describe each Make target with a `##` comment.
  Runbooks load terminal helpers from `scripts/lab-shell.sh` instead of
  defining their own.
  When moving or consolidating scripts, check Make targets, CI consumers,
  tests and documentation together and update all affected references.

## Protect credentials and environments

- Keep secrets, private keys, kubeconfigs, Terraform state and saved plans
  out of Git, logs and documentation. Use dummy values in examples. Review
  the actual diff and new files even when ignore rules are present.
- Use least privilege and short-lived credentials. Keep routine CI validation
  independent of cluster administrator access.
- Confirm the target context, namespace or AWS account and region before
  changing a live environment. Obtain explicit authorization before deploying,
  creating billable resources or performing destructive operations. Document
  how to recover before making the change.

## Pin dependencies

- Pin tool, Kubernetes, chart and Terraform module versions. Pin container
  images by digest and GitHub Actions by full commit SHA. Avoid floating tags.
- Declare Terraform and provider version constraints and commit each root
  module's `.terraform.lock.hcl`. Review lock file changes with upgrades.
- Verify Linux ARM64 image support on the local target. Record compatibility
  and resource requirements when adding a component.

## Definition of Done

Every implementation includes current documentation and validation.
Before declaring it complete, verify the change and its recovery path
within the authorised scope. Report any untested steps.

- Inspect `git status --short --untracked-files=all`, `git diff` and
  `git diff --cached`. Read new files separately. Run `git diff --check` and
  `git diff --cached --check` for whitespace errors.
- For documentation and layout changes, check paths, relative links and
  affected ignore rules with `git check-ignore`.
- As code is introduced, run the relevant checks. Format and validate
  Terraform, render and schema-check manifests, lint scripts and run affected
  tests. Use a live cluster only when the task authorizes it.
- Report checks run, results, skipped checks and any remaining risks.
  Keep commits and pushes within the user's explicit instructions.

## Keep documentation current

- Update the [infrastructure setup guide](docs/runbooks/infrastructure-setup.md)
  and relevant runbooks in the same change as the implementation. A new
  engineer must be able to reproduce the environment from a clean checkout
  using the repository alone, without chat history or undocumented local state.
- Document every installation and configuration step and every infrastructure
  provisioning command in execution order. Include versions, working directory,
  shell settings, target, purpose and expected output. Distinguish first-time
  setup from routine operations.
- Include executable verification after each stage. Explain symptoms,
  diagnostic commands, corrective actions and how to verify recovery.
  Redact sensitive output.
- Document rollback and recovery, including backup requirements, possible
  data loss and how to restore previous contexts. Separate destructive actions
  from normal setup and require explicit authorisation.
- Check examples, links, versions and paths against the repository. Record
  which procedures were tested live and which were checked only offline.
- Update the README when implemented capabilities or the roadmap change.
  Distinguish tested behaviour from proposals.
- Record significant design decisions with context, alternatives and
  consequences in `docs/decisions/`. Update architecture diagrams or
  descriptions when ownership or dependencies change.
