#!/bin/bash
# Validate the packages under applications/ and the plain Kubernetes manifests.
set -euo pipefail

# shellcheck source=scripts/validate/shared.sh
source "$(dirname "${BASH_SOURCE[0]}")/shared.sh"

# The Nginx source must never include the shared namespace or its policies.
# Check the rendered identities as well as schemas, which permit all these kinds.
check_nginx() {
  manifest_array |
    jq -e 'all(.[]; .metadata.namespace=="platform-lab" and .metadata.name=="nginx") and
      all(.[]; .metadata.annotations["argocd.argoproj.io/sync-options"]==null and
        .metadata.annotations["argocd.argoproj.io/hook"]==null) and
      (map(.kind) | sort)==["Deployment","Ingress","Service"] and
      all(.[] | select(.kind=="Deployment") | .spec;
        .replicas==2 and .strategy.type=="RollingUpdate" and
        .strategy.rollingUpdate=={"maxSurge":1,"maxUnavailable":0} and
        all(.template.spec.containers[];
          .startupProbe and .readinessProbe and .livenessProbe and
          .resources.requests.cpu and .resources.requests.memory and
          .resources.limits.cpu and .resources.limits.memory))' >/dev/null ||
    die "Review Nginx resource identities, hooks, two-replica rollout, probes and resource budget."
}

validate_kubernetes() {
  local dir file rendered
  local -a standalone operator
  require_tools kubectl kubeconform
  # Kustomize supplies selectors and namespaces missing from the source fragments.
  log "Validating against Kubernetes $version (strict)"
  standalone=(tests/kubernetes/*.yaml tests/kubernetes/*.yml)
  operator=(environments/local/{argocd,platform-lab}/*.yaml)
  [[ -f applications/nginx/kustomization.yaml ]] || die "Missing Nginx Kustomization."
  for file in environments/local/argocd/namespace.yaml environments/local/platform-lab/{access,namespace,resourcequota,limitrange}.yaml; do
    [[ -s "$file" ]] || die "Missing operator-managed resource: $file"
  done
  for dir in tests/kubernetes/*/ applications/*/; do
    if [[ -f "${dir}kustomization.yaml" ]]; then
      [[ ! -f "${dir}Chart.yaml" ]] || die "Choose one package format in $dir."
      log "Rendering $dir"
      rendered=$(kubectl kustomize "$dir" | ruby scripts/check-secrets.rb --rendered)
      manifest_array <<<"$rendered" | ruby scripts/check-rbac.rb workload
      scan_render "kustomize-${dir%/}" <<<"$rendered"
      validate_resources <<<"$rendered"
      if [[ "$dir" == applications/nginx/ ]]; then check_nginx <<<"$rendered"; fi
    elif [[ "$dir" == tests/kubernetes/* ]]; then
      standalone+=("$dir"*.yaml "$dir"*.yml)
    fi
  done
  ((${#standalone[@]} > 0)) || die "No standalone Kubernetes manifests found."
  # Join bootstrap grants with the manual reader. Chart-owned accounts
  # are checked where each pinned package is rendered below.
  for file in "${standalone[@]}" environments/local/platform-lab/{resourcequota,limitrange}.yaml \
    environments/local/*/{access,namespace}.yaml; do
    printf '%s\n' '---'
    cat "$file"
  done | manifest_array | ruby scripts/check-rbac.rb project "v${version%.*}"
  validate_resources "${standalone[@]}" "${operator[@]}"
}

render_chart() {
  helm template "$@" --include-crds | ruby scripts/check-secrets.rb --rendered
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
    # Kustomize packages are checked by validate-kubernetes. An incomplete Helm
    # package must still fail rather than silently dropping out of CI.
    if [[ -f "$chart/kustomization.yaml" ]]; then
      [[ ! -f "$chart/Chart.yaml" ]] || die "Choose one package format in $chart."
      if [[ -n "${APP:-}" && "$mode" == render-helm ]]; then
        die "Use kubectl kustomize $chart for this application."
      fi
      continue
    fi
    [[ -f "$chart/Chart.yaml" ]] || die "Missing $chart/Chart.yaml."
    metadata=$(yaml_json "$chart/Chart.yaml")
    # Build dependencies from the reviewed lock. Resolving new versions belongs
    # in a deliberate chart update, outside validation.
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
      local rendered
      rendered=$(render_chart "$release" "$chart" "${options[@]}")
      manifest_array <<<"$rendered" | ruby scripts/check-rbac.rb workload
      scan_render "helm-$release" <<<"$rendered"
      validate_resources <<<"$rendered"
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

case "${1:-}" in
  validate-kubernetes) validate_kubernetes ;;
  validate-helm | render-helm) helm_charts "$1" ;;
  *) die "Unknown workload target. Run make help-all." ;;
esac
