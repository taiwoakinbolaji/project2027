#!/bin/bash
set -euo pipefail

# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
require_tools git shellcheck shfmt pre-commit k3d kubectl jq ruby
files=(scripts/*.sh scripts/validate/*.sh tests/*.sh)
for file in "${files[@]}"; do /bin/bash -n "$file"; done
shellcheck -x "${files[@]}"
shfmt -ln bash -i 2 -ci -d "${files[@]}"
read_settings
work=$(mktemp -d /private/tmp/project2027-validation.XXXXXXXX)
trap 'rm -rf -- "${work:?}"' EXIT
# Exercise the installed K3d parser in scratch space and simulate the lifecycle
# with mock tools. Contributors can run validation with Colima stopped.
k3d config migrate "$CLUSTER_YAML" "$work/schema.yaml"
/bin/bash tests/lifecycle.sh
git diff --check
git diff --cached --check
pre-commit validate-config
# Include new files before staging so the first local check covers the whole change.
git ls-files -z --cached --others --exclude-standard | xargs -0 pre-commit run --files
log "Validation complete."
