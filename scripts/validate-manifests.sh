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

validate_kubernetes() {
  local dir
  local -a standalone
  require_tools kubectl kubeconform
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
}

render_chart() {
  helm template "$@" --include-crds
}

helm_charts() {
  local mode=$1 client chart release metadata count=0
  local -a options
  client=$(/bin/bash "$ROOT/scripts/helm-cli.sh" check)
  if [[ "$mode" == validate-helm ]]; then
    require_tools kubeconform
    log "$client"
  fi

  for chart in applications/*/; do
    chart=${chart%/}
    release=${chart##*/}
    if [[ "$mode" == render-helm && -n "${APP:-}" && "$release" != "$APP" ]]; then continue; fi
    [[ -f "$chart/Chart.yaml" ]] || die "Missing $chart/Chart.yaml."
    metadata=$(yaml_json "$chart/Chart.yaml")
    if jq -e '(.dependencies // []) | length > 0' <<<"$metadata" >/dev/null; then
      [[ -s "$chart/Chart.lock" ]] || die "Missing $chart/Chart.lock. Review and lock dependencies first."
      jq -e 'all(.dependencies[]; .version | test("^[0-9]+[.][0-9]+[.][0-9]+([-+][0-9A-Za-z.+-]+)?$"))' \
        <<<"$metadata" >/dev/null || die "Pin exact dependency versions in $chart/Chart.yaml."
      helm dependency build "$chart" >&2
    fi

    options=(--namespace "$release" --kube-version "$version")
    if [[ -f "$chart/values-local.yaml" ]]; then options+=(-f "$chart/values-local.yaml"); fi
    if [[ "$mode" == validate-helm ]]; then
      log "Checking $chart against Kubernetes $version (strict)"
      helm lint "$chart" --strict --with-subcharts "${options[@]}"
      render_chart "$release" "$chart" "${options[@]}" | validate_resources
    else
      render_chart "$release" "$chart" "${options[@]}"
    fi
    count=$((count + 1))
  done
  if ((count == 0)); then
    if [[ "$mode" == render-helm && -n "${APP:-}" ]]; then die "Unknown application: $APP"; fi
    echo "No charts under applications/. Helm chart checks and rendering skipped." >&2
  fi
}

shopt -s nullglob
case "${1:-}" in
  validate-kubernetes) validate_kubernetes ;;
  validate-helm | render-helm) helm_charts "$1" ;;
  *) die "Expected validate-kubernetes, validate-helm or render-helm." ;;
esac
