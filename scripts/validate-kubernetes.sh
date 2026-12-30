#!/bin/bash
set -euo pipefail

# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
require_tools ruby jq

# Use the Kubernetes patch from the K3s image even on runners without a cluster.
version=$(yaml_json "$CLUSTER_YAML" | jq -er '
  .image | capture(":v(?<version>[0-9]+[.][0-9]+[.][0-9]+)-k3s[0-9]+@sha256:[a-f0-9]{64}$").version
') ||
  die "Cannot derive Kubernetes version from the pinned K3s image in $CLUSTER_YAML."
schemas=https://raw.githubusercontent.com/yannh/kubernetes-json-schema/d1c4696e4196b30341bd6831f1eaead0585ce936

validate_resources() {
  kubeconform -strict -summary -verbose -kubernetes-version "$version" \
    -schema-location "$schemas/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json" "$@"
}

shopt -s nullglob
case "${1:-validate-kubernetes}" in
  validate-helm | render-helm)
    # shellcheck source=scripts/validate-helm.sh
    source "$ROOT/scripts/validate-helm.sh"
    helm_charts "$1" "$version"
    exit 0
    ;;
  validate-kubernetes) require_tools kubectl kubeconform ;;
  *) die "Unknown validation target: $1" ;;
esac

# Kustomize supplies selectors and namespaces missing from the source fragments.
log "Validating against Kubernetes $version (strict)"
standalone=(tests/kubernetes/*.yaml tests/kubernetes/*.yml)
for dir in tests/kubernetes/*/; do
  if [[ -f "${dir}kustomization.yaml" ]]; then
    log "Rendering $dir"
    kubectl kustomize "$dir" | validate_resources
  else
    standalone+=("$dir"*.yaml "$dir"*.yml)
  fi
done
((${#standalone[@]} > 0)) || die "No standalone Kubernetes manifests found."
validate_resources "${standalone[@]}"
