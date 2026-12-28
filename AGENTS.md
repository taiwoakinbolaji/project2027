# Engineering standards

These rules apply throughout the repository. The README describes the current
implementation and the roadmap. Planned work requires its own request.

## Work in small increments

- Read the relevant files and check `git status` before editing. Preserve
  existing changes and keep unrelated cleanup out of the diff.
- Define one observable outcome for each change. Implement the smallest
  complete step, verify it and document the result before expanding scope.
- Keep environment choices under `clusters/`, reusable services under
  `platform/` or `observability/`, and infrastructure under `infrastructure/`.
  Give each resource a single owner to prevent conflicting updates.
- Prefer clear, repeatable commands. Make automation safe to rerun and fail
  clearly when a prerequisite is missing. Remove a directory's `.gitkeep`
  when its first real tracked file is added.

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

## Validate each change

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

- Update the README when implemented capabilities or the roadmap change.
  Distinguish tested behaviour from proposals.
- Record significant design decisions with context, alternatives and
  consequences in `docs/decisions/`. Update architecture diagrams or
  descriptions when ownership or dependencies change.
- Include prerequisites, target environment, commands, expected results and
  rollback steps in runbooks. For troubleshooting, record the symptom,
  diagnosis, fix and a way to verify recovery. Redact sensitive output.
