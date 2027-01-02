#!/bin/bash
# Validate the Argo CD bootstrap chart, AppProjects, Applications and lab access.
set -euo pipefail

# shellcheck source=scripts/validate/shared.sh
source "$(dirname "${BASH_SOURCE[0]}")/shared.sh"

validate_argocd() (
  require_tools curl shasum kubeconform
  /bin/bash "$ROOT/scripts/helm-cli.sh" check
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  fetch_argocd_chart "$work/chart.tgz"
  options=(--namespace argocd --kube-version "$version" -f bootstrap/argocd/values.yaml)
  helm lint "$work/chart.tgz" --strict "${options[@]}"
  # Check chart-owned bindings and the two overridden ClusterRoles in memory.
  helm template argocd "$work/chart.tgz" "${options[@]}" --skip-crds >"$work/argocd.yaml"
  scan_render argocd <"$work/argocd.yaml"
  manifest_array <"$work/argocd.yaml" >"$work/argocd.json"
  ruby scripts/check-rbac.rb argocd <"$work/argocd.json"
  jq -r '.[] | select(.kind=="NetworkPolicy") | "---", tojson' "$work/argocd.json" | validate_resources
  # Validate the route after Helm expands the hostname and release namespace.
  # The live Traefik CRD is checked separately before installation or upgrade.
  helm template argocd "$work/chart.tgz" "${options[@]}" \
    --show-only templates/extra-manifests.yaml --show-only templates/argocd-server/service.yaml \
    --show-only templates/argocd-configs/argocd-cm.yaml --show-only templates/argocd-configs/argocd-cmd-params-cm.yaml |
    manifest_array |
    jq -e --argjson cluster "$(yaml_json "$CLUSTER_YAML")" '
      any($cluster.ports[]; .port=="127.0.0.1:8443:443/tcp" and .nodeFilters==["loadbalancer"]) and
      all(.[]; .metadata.namespace=="argocd") and
      any(.[]; .metadata.name=="argocd-cm" and .data.url=="https://argocd.localhost:8443" and
        .data["users.anonymous.enabled"]=="false") and
      any(.[]; .metadata.name=="argocd-cmd-params-cm" and (.data["server.insecure"] // "false")=="false") and
      any(.[]; .kind=="Service" and .metadata.name=="argocd-server" and .spec.type=="ClusterIP" and
        (.spec.externalIPs | length)==0 and any(.spec.ports[]; .name=="https" and .port==443)) and
      ([.[] | select(.kind=="IngressRouteTCP")] | length==1 and
        .[0].apiVersion=="traefik.io/v1alpha1" and .[0].metadata.name=="argocd-server" and
        .[0].spec=={"entryPoints":["websecure"],"tls":{"passthrough":true},
          "routes":[{"match":"HostSNI(`argocd.localhost`)","services":[{"name":"argocd-server","port":443}]}]})
    ' >/dev/null || die "Check the rendered Argo CD TLS route, private Service, dashboard URL and K3d loopback binding."
  log "Argo CD dashboard route and TLS settings passed."
  # Extract schemas from the exact CRDs installed by this chart. Close typed
  # objects to catch unknown fields while preserving open maps and extensions.
  helm template argocd "$work/chart.tgz" "${options[@]}" \
    --show-only templates/crds/crd-application.yaml --show-only templates/crds/crd-appproject.yaml |
    crd_schemas "$work" application appproject
  # Only local has a registered GitOps configuration. Each future environment
  # needs its own reviewed destinations and permissions before joining this check.
  projects=(environments/local/projects/*.yaml environments/local/projects/*.yml)
  apps=(environments/local/applications/*.yaml environments/local/applications/*.yml)
  ((${#projects[@]} && ${#apps[@]})) || die "Missing AppProject or Application manifests."
  kubeconform -strict -summary -verbose -schema-location "$work/{{.ResourceKind}}-{{.ResourceAPIVersion}}.json" \
    "${projects[@]}" "${apps[@]}"
  # A schema-valid manifest can still grant wildcard access or target the wrong
  # repository. Check the lab's policy separately from the upstream CRDs.
  for project in "${projects[@]}"; do
    yaml_json "$project" | jq -e '(.spec.roles|length)==0 and (.spec.sourceNamespaces|length)==0 and
      .spec.clusterResourceWhitelist==[] and all(.spec.sourceRepos[];contains("*")|not)' >/dev/null ||
      die "Review project roles, source namespaces and scope: $project"
    case "$project" in */monitoring.yaml | */logging.yaml | */tempo.yaml | */sealed-secrets.yaml | */cert-manager.yaml | */lab-certificates.yaml) continue ;; esac
    yaml_json "$project" | jq -e '
      .apiVersion=="argoproj.io/v1alpha1" and .kind=="AppProject" and .metadata.namespace=="argocd" and
      .metadata.name=="project2027" and .spec.sourceRepos==["https://github.com/taiwoakinbolaji/project2027.git"] and
      .spec.destinations==[{"server":"https://kubernetes.default.svc","namespace":"platform-lab"}] and
      (.spec.clusterResourceWhitelist | length==0) and
      (.spec.namespaceResourceWhitelist | map([.group,.kind]) | sort) ==
        [["","Service"],["apps","Deployment"],["networking.k8s.io","Ingress"]]
    ' >/dev/null || die "Expected a restricted local AppProject in $project."
  done
  for app in "${apps[@]}"; do
    # The multi-source Applications have separate policy checks below.
    case "$app" in */security-events.yaml | */monitoring.yaml | */loki.yaml | */alloy.yaml | */tempo.yaml | */sealed-secrets.yaml | */cert-manager.yaml | */lab-certificates.yaml) continue ;; esac
    yaml_json "$app" | jq -e --argjson policy "$(yaml_json environments/local/projects/lab.yaml)" '
      .apiVersion=="argoproj.io/v1alpha1" and .kind=="Application" and .metadata.namespace=="argocd" and
      .spec.source.repoURL==$policy.spec.sourceRepos[0] and .spec.destination==$policy.spec.destinations[0] and
      .spec.project=="project2027" and .spec.source.targetRevision=="main" and .spec.sources==null and
      .operation==null and
      (if .metadata.name=="nginx" then
        .spec.source.path=="applications/nginx" and .spec.source.kustomize==null and
        (.metadata.finalizers | length)==0 and (.spec.ignoreDifferences | length)==0 and
        (.spec.syncPolicy.syncOptions | sort)==["FailOnSharedResource=true","Prune=false"] and
        .spec.syncPolicy.retry=={"limit":3,"backoff":{"duration":"5s","factor":2,"maxDuration":"20s"}} and
        (.spec.syncPolicy.automated |
          (.enabled | type)=="boolean" and .selfHeal==true and .prune==false and .allowEmpty==false)
      else
        .spec.syncPolicy.automated==null
      end)
    ' >/dev/null || die "Check $app. Only Nginx may auto-sync and self-heal from main with bounded retries and no pruning."
  done
  validate_resources environments/local/platform-lab/access.yaml
  # The project limits what Argo CD may sync. Kubernetes must independently
  # deny the workload writer access to namespace policy and deletion.
  manifest_array <environments/local/platform-lab/access.yaml |
    jq -e '[.[] | select(.kind=="Role")] | length==1 and
      .[0].metadata.name=="argocd-lab-writer" and .[0].metadata.namespace=="platform-lab" and
      (.[0].rules | all(.[]; (.verbs|sort)==["create","patch","update"]) and
       (map(.resources[])|sort)==["deployments","ingresses","services"])' >/dev/null ||
    die "Check the platform-lab writer Role. Namespace policies are operator-managed."
)

validate_argocd
