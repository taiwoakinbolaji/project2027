#!/bin/bash
# Archive hashes come from Aqua's signed list. Recheck the executable on every use.
set -euo pipefail
umask 077
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
version=0.77.0
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    platform=macOS-ARM64
    archive=83a0ed9b360e31c07b9bdfed3dadea01136f83fbe3b7f6f57112b2aa033783c5
    binary=eb265d494ade6a6a90dbd0af98b3443e4c8787bd3e2b6f2c7863d73b253a84b2
    ;;
  Linux-x86_64)
    platform=Linux-64bit
    archive=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
    binary=ced1c210b96d6c27142c6d08b2abcd5a818cc3248c9d98deb23e8f93ed39ac37
    ;;
  *) die "Unsupported Trivy host." ;;
esac

require_tools shasum tar curl
mkdir -p .local
work=$(mktemp -d .local/install.XXXXXXXX)
trap 'rm -rf -- "${work:?}"' EXIT
verify() {
  [[ -x "$1" && ! -L "$1" ]] && echo "$binary  $1" | shasum -a 256 -c - >/dev/null
}
if [[ ${1:-} == install-trivy ]] && ! verify .local/trivy; then
  url="https://github.com/aquasecurity/trivy/releases/download/v$version/trivy_${version}_$platform.tar.gz"
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 "$url" -o "$work/archive"
  echo "$archive  $work/archive" | shasum -a 256 -c -
  tar -xzf "$work/archive" -C "$work" trivy
  verify "$work/trivy" || die "Unexpected Trivy binary."
  mv -f "$work/trivy" .local/trivy
fi
verify .local/trivy || die "Missing or invalid scanner. Run make install-trivy."
actual=$(env -i PATH="$PATH" HOME="$ROOT/$work" .local/trivy --config='' --version | head -1)
[[ "$actual" == "Version: $version" ]] || die "Unexpected Trivy version."
echo "Verified Trivy $version ($platform)"
