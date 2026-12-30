#!/bin/bash
# Routine validation only checks PATH. Installation requires make install-helm.
set -euo pipefail
version=v4.3.3

# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

current=$(type -P helm || true)
actual=missing
if [[ -n "$current" ]]; then actual=$("$current" version --template '{{.Version}}'); fi

case "${1:-check}" in
  check)
    [[ "$actual" == "$version" ]] || die "Expected Helm $version on PATH, found $actual. Run make install-helm."
    echo "Helm $actual ($current)"
    exit 0
    ;;
  install) ;;
  *) die "Usage: /bin/bash scripts/helm-cli.sh [check|install]" ;;
esac

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    platform=darwin-arm64
    sha=f9159afca8952e25e7fd4f9b74b07cb402b11a6c38c5366f930cfd2ef27f5462
    ;;
  Linux-x86_64)
    platform=linux-amd64
    sha=6cdf79e68da335e67f615c89c9ff090ff4733dbfef5ee8fd5f93ffbdd7460656
    ;;
  *) die "No verified Helm archive for this platform." ;;
esac

bin=${HELM_BIN_DIR:-/usr/local/bin}
if [[ "$actual" != "$version" ]]; then
  # Avoid shadowing a package-managed Helm on the Mac. CI has a disposable
  # bin directory at the front of PATH for the duration of the job.
  if [[ "${GITHUB_ACTIONS:-}" != true && -n "$current" && "$current" != "$bin/helm" ]]; then
    die "Helm already exists at $current. Upgrade it with its package manager."
  fi
  [[ ! -L "$bin/helm" ]] || die "Refusing to replace a symlink. Use its package manager."
  [[ ":$PATH:" == *":$bin:"* ]] || die "Add $bin to PATH before installing."

  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  curl -fsSL --retry 3 "https://get.helm.sh/helm-$version-$platform.tar.gz" -o "$work/helm.tgz"
  (cd "$work" && echo "$sha  helm.tgz" | shasum -a 256 -c -)
  tar -xzf "$work/helm.tgz" -C "$work" "$platform/helm"
  [[ $("$work/$platform/helm" version --template '{{.Version}}') == "$version" ]] ||
    die "Unexpected Helm version in archive."

  if [[ -w "$bin" ]]; then
    install -m 0755 "$work/$platform/helm" "$bin/helm"
  else
    [[ "$bin" == /usr/local/bin ]] || die "Not writable: $bin"
    if [[ ! -d "$bin" ]]; then sudo mkdir -p "$bin"; fi
    sudo install -m 0755 "$work/$platform/helm" "$bin/helm"
  fi
  hash -r
  [[ $(type -P helm) == "$bin/helm" ]] || die "Another helm takes precedence on PATH."
fi

[[ $(helm version --template '{{.Version}}') == "$version" ]] || die "Helm version verification failed."
echo "Using $(type -P helm) ($version)"

# Retire only the identical binary from the previous project installer.
cached="${XDG_CACHE_HOME:-$HOME/.cache}/project2027/helm/$version-$platform/helm"
if [[ $(type -P helm) == /usr/local/bin/helm && -f "$cached" && ! -L "$cached" ]] &&
  cmp -s "$cached" /usr/local/bin/helm; then
  rm -- "$cached"
fi
