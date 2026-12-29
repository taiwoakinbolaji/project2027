#!/bin/bash
set -euo pipefail

# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
require_tools git shellcheck shfmt yamllint pre-commit k3d kubectl jq ruby
files=(scripts/*.sh tests/*.sh)
for file in "${files[@]}"; do /bin/bash -n "$file"; done
shellcheck -x "${files[@]}"
shfmt -ln bash -i 2 -ci -d "${files[@]}"
yamllint .
for lab in tests/kubernetes/*/kustomization.yaml; do
  kubectl kustomize "${lab%/*}" >/dev/null
done
read_settings
work=$(mktemp -d /private/tmp/project2027-validation.XXXXXXXX)
trap 'rm -rf -- "${work:?}"' EXIT
k3d config migrate "$CLUSTER_YAML" "$work/schema.yaml"
/bin/bash tests/lifecycle.sh
git diff --check
git diff --cached --check
pre-commit validate-config
git ls-files -z --cached --others --exclude-standard | xargs -0 pre-commit run --files
log "Validation complete."
