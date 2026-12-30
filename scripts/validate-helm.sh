#!/bin/bash
# Sourced by validate-kubernetes.sh to share its Kubernetes version and strict schemas.

project_helm() { /bin/bash "$ROOT/scripts/helm.sh" "$@"; }

helm_charts() {
  local mode=$1 version=$2 chart release metadata count=0
  local -a options
  if [[ "$mode" == validate-helm ]]; then
    require_tools kubeconform
    project_helm version --short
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
      project_helm dependency build "$chart" >&2
    fi

    options=(--namespace "$release" --kube-version "$version")
    if [[ -f "$chart/values-local.yaml" ]]; then options+=(-f "$chart/values-local.yaml"); fi
    if [[ "$mode" == validate-helm ]]; then
      log "Checking $chart against Kubernetes $version (strict)"
      project_helm lint "$chart" --strict --with-subcharts "${options[@]}"
      project_helm template "$release" "$chart" --include-crds "${options[@]}" | validate_resources
    else
      project_helm template "$release" "$chart" --include-crds "${options[@]}"
    fi
    count=$((count + 1))
  done
  if ((count == 0)); then
    if [[ "$mode" == render-helm && -n "${APP:-}" ]]; then die "Unknown application: $APP"; fi
    echo "No charts under applications/. Helm chart checks and rendering skipped." >&2
  fi
}
