#!/bin/bash
# Validate or print the Sealed Secrets, cert-manager and runtime pilot resources.
set -euo pipefail

# shellcheck source=scripts/validate/shared.sh
source "$(dirname "${BASH_SOURCE[0]}")/shared.sh"

sealed_chart() (
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  /bin/bash "$ROOT/scripts/helm-cli.sh" check >&2
  fetch_sealed_chart "$work/chart.tgz"
  if [[ $1 == sealed-secrets-crd ]]; then
    helm show crds "$work/chart.tgz"
    exit
  fi
  app=$(yaml_json environments/local/applications/sealed-secrets.yaml)
  jq -e --argjson project "$(yaml_json environments/local/projects/sealed-secrets.yaml)" '
    .metadata.name=="sealed-secrets" and .metadata.namespace=="argocd" and
    .spec.project==$project.metadata.name and .spec.project=="sealed-secrets" and
    .spec.destination=={namespace:"sealed-secrets",server:"https://kubernetes.default.svc"} and
    $project.spec.destinations==[.spec.destination] and $project.spec.clusterResourceWhitelist==[] and
    $project.spec.namespaceResourceWhitelist==[{group:"",kind:"Service"},{group:"apps",kind:"Deployment"}] and
    .spec.sources[0].chart=="sealed-secrets" and .spec.sources[0].helm=={
      releaseName:"sealed-secrets",skipCrds:true,valueFiles:["$values/platform/sealed-secrets/values.yaml"]} and
    .spec.sources[1].targetRevision=="main" and .spec.sources[1].ref=="values" and
    [.spec.sources[].repoURL]==$project.spec.sourceRepos and $project.spec.sourceRepos==
      ["https://bitnami.github.io/sealed-secrets","https://github.com/taiwoakinbolaji/project2027.git"] and
    (.metadata.finalizers|length)==0 and
    .spec.syncPolicy.automated=={enabled:true,selfHeal:true,prune:false,allowEmpty:false} and
    .spec.syncPolicy.syncOptions==["FailOnSharedResource=true","Prune=false","Delete=false"]
  ' <<<"$app" >/dev/null || die "Check Sealed Secrets GitOps boundaries."
  options=(--namespace sealed-secrets --kube-version "$version" -f platform/sealed-secrets/values.yaml)
  helm lint "$work/chart.tgz" --strict "${options[@]}"
  helm template sealed-secrets "$work/chart.tgz" "${options[@]}" --skip-crds >"$work/controller.yaml"
  scan_render sealed-secrets <"$work/controller.yaml"
  {
    cat environments/local/sealed-secrets/namespace.yaml
    cat "$work/controller.yaml"
  } |
    manifest_array | ruby scripts/check-rbac.rb sealed-secrets
  manifest_array <"$work/controller.yaml" | jq -e '
    (map(.kind)|sort)==["Deployment","Service","Service"] and
    all(.[]|select(.kind=="Service");.spec.type=="ClusterIP" and (.spec.externalIPs|length)==0) and
    (.[]|select(.kind=="Deployment")|.spec.template.spec |
      .serviceAccountName=="sealed-secrets" and .securityContext.seccompProfile.type=="RuntimeDefault" and
      (.containers|length)==1 and (.containers[0] |
        (.image|test("^docker.io/bitnami/sealed-secrets-controller:[0-9.]+@sha256:[a-f0-9]{64}$")) and
        (.args|contains(["--skip-recreate","--additional-namespaces","monitoring","--update-status"])) and
        .readinessProbe.httpGet.path=="/readyz" and .livenessProbe.httpGet.path=="/healthz" and
        (.securityContext|.runAsNonRoot and .readOnlyRootFilesystem and .allowPrivilegeEscalation==false
          and .capabilities.drop==["ALL"])))
  ' >/dev/null || die "Unexpected controller workload or exposure."
  manifest_array <environments/local/sealed-secrets/access.yaml | jq -e '
    all(.[]; . as $role | all(.rules[]? | select(.resources|index("secrets"));
      (.verbs==["get","list","create"] and $role.metadata.namespace=="sealed-secrets") or
      (.verbs==["get","update"] and $role.metadata.namespace=="monitoring" and .resourceNames==["metrics-auth"])))
  ' >/dev/null || die "Unexpected Secret permissions."
  helm show crds "$work/chart.tgz" | crd_schemas "$work" sealedsecret
  test -s "$work/sealedsecret-v1alpha1.json"
  files=("$work/controller.yaml" environments/local/sealed-secrets/*.yaml observability/prometheus/resources/metrics-auth.yaml)
  validate_resources -schema-location "$work/{{.ResourceKind}}-{{.ResourceAPIVersion}}.json" "${files[@]}"
)

cert_manager() (
  local work app digest release chart base
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  base=environments/local/cert-manager
  /bin/bash scripts/helm-cli.sh check >&2
  app=$(yaml_json environments/local/applications/cert-manager.yaml)
  release=$(jq -er '.metadata.annotations["project2027.dev/chart-version"]|select(test("^v[0-9]+[.][0-9]+[.][0-9]+$"))' <<<"$app")
  digest=$(jq -er '.metadata.annotations["project2027.dev/chart-sha256"]|select(test("^[a-f0-9]{64}$"))' <<<"$app")
  chart="$work/cert-manager-$release.tgz"
  curl -fsSL --retry 3 -o "$work/key.gpg" \
    https://cert-manager.io/public-keys/cert-manager-keyring-2021-09-20-1020CF3C033D4F35BAE1C19E1226061C665DF13E.gpg
  echo "3c150100c94f127dc92acbc5d71dc6417cd87b726fc542ea5e15e8f98653284c  $work/key.gpg" | shasum -a 256 -c - >&2
  helm pull oci://quay.io/jetstack/charts/cert-manager --version "$release" --destination "$work" \
    --verify --keyring "$work/key.gpg" >&2
  echo "$digest  $chart" | shasum -a 256 -c - >&2
  # Upstream uses a v-prefixed chart version. Fail on every other warning.
  helm lint "$chart" -f platform/cert-manager/values.yaml >"$work/lint" || {
    cat "$work/lint" >&2; exit 1
  }
  if grep -F '[WARNING]' "$work/lint" | grep -Fv "[WARNING] Chart.yaml: version '$release' is not a valid SemVerV2" >&2; then
    die "Unexpected cert-manager lint warning."
  fi
  helm template cert-manager "$chart" --namespace cert-manager --kube-version "$version" -f platform/cert-manager/values.yaml |
    ruby scripts/cert-manager.rb "$work"
  if [[ $1 == render-cert-manager ]]; then
    cat "$work/workloads.yaml"
    exit
  fi
  cmp "$work/workloads.yaml" platform/cert-manager/workloads/workloads.yaml ||
    die "Regenerate platform/cert-manager/workloads/workloads.yaml with make render-cert-manager."
  ruby scripts/check-rbac.rb cert-manager <"$work/pods.json"
  if [[ $1 == cert-manager-bootstrap ]]; then
    cat "$work/crds.yaml" "$work/access.yaml"
    exit
  fi
  scan_render cert-manager <"$work/workloads.yaml"
  crd_schemas "$work" certificate clusterissuer <"$work/crds.yaml"
  validate_resources -schema-location "$work/{{.ResourceKind}}-{{.ResourceAPIVersion}}.json" \
    "$work/workloads.yaml" "$work/access.yaml" "$base"/*.yaml "$base"/certificates/*.yaml
  ruby scripts/check-certificates.rb "$work/pods.json"
)

# The Falco pilot and audit reader stay inside the logging project.
validate_events() {
  local pilot
  pilot=$(kubectl kustomize observability/security | ruby scripts/check-secrets.rb --rendered)
  validate_resources <<<"$pilot"
  manifest_array <<<"$pilot" | ruby scripts/check-rbac.rb security-events
  manifest_array <<<"$pilot" | jq -e '
    all(.[];.metadata.namespace=="logging") and
    (map(.kind)|sort)==["ConfigMap","ConfigMap","DaemonSet","DaemonSet","ServiceAccount","ServiceAccount"] and
    ([.[]|select(.kind=="DaemonSet")|.metadata.name]|sort)==["audit-reader","falco-pilot"] and
    all(.[]|select(.kind=="ServiceAccount");.automountServiceAccountToken==false)' >/dev/null
  yaml_json environments/local/applications/security-events.yaml | jq -e '
    .spec.project=="logging" and .operation==null and .metadata.finalizers==null and
    .spec.destination=={server:"https://kubernetes.default.svc",namespace:"logging"} and
    .spec.source=={repoURL:"https://github.com/taiwoakinbolaji/project2027.git",targetRevision:"main",path:"observability/security"} and
    .spec.syncPolicy=={syncOptions:["FailOnSharedResource=true","Prune=false","Delete=false"]}' >/dev/null
  scan_render security-events <<<"$pilot"
}

case "${1:-}" in
  validate-secrets | sealed-secrets-crd) sealed_chart "$1" ;;
  validate-cert-manager | cert-manager-bootstrap | render-cert-manager) cert_manager "$1" ;;
  validate-events) validate_events ;;
  *) die "Unknown security target. Run make help-all." ;;
esac
