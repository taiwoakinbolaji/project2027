#!/bin/bash
# Keep the project client separate from the operator's system Helm installation.
set -euo pipefail
version=v4.3.3
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    platform=darwin-arm64
    sha=f9159afca8952e25e7fd4f9b74b07cb402b11a6c38c5366f930cfd2ef27f5462
    ;;
  Linux-x86_64)
    platform=linux-amd64
    sha=6cdf79e68da335e67f615c89c9ff090ff4733dbfef5ee8fd5f93ffbdd7460656
    ;;
  *)
    echo "No verified Helm archive for this platform." >&2
    exit 1
    ;;
esac

bin="${XDG_CACHE_HOME:-$HOME/.cache}/project2027/helm/$version-$platform"
install_client() (
  umask 077
  mkdir -p "$bin"
  work=$(mktemp -d "$bin/download.XXXXXXXX")
  trap 'rm -rf -- "${work:?}"' EXIT
  curl -fsSL --retry 3 "https://get.helm.sh/helm-$version-$platform.tar.gz" -o "$work/helm.tgz"
  (cd "$work" && echo "$sha  helm.tgz" | shasum -a 256 -c - >&2)
  tar -xzf "$work/helm.tgz" -C "$work" "$platform/helm"
  mv "$work/$platform/helm" "$bin/helm"
)
if [[ ! -x "$bin/helm" ]]; then install_client; fi
"$bin/helm" "$@"
