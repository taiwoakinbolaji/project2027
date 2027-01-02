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

manifest_array() {
  ruby -ryaml -rjson -e 'puts JSON.generate(YAML.load_stream(STDIN.read))'
}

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

# The scanner owns this private scratch directory and its cleanup.
scan_render() {
  if [[ -n "${SCAN_RENDER_DIR:-}" ]]; then
    cat >"$SCAN_RENDER_DIR/${1//\//-}.yaml"
  fi
}

validate_kubernetes() {
  local dir file rendered
  local -a standalone
  require_tools kubectl kubeconform
  # Kustomize supplies selectors and namespaces missing from the source fragments.
  log "Validating against Kubernetes $version (strict)"
  standalone=(tests/kubernetes/*.yaml tests/kubernetes/*.yml
    environments/local/namespaces/*/*.yaml environments/local/namespaces/*/*.yml)
  [[ -f applications/nginx/kustomization.yaml ]] || die "Missing Nginx Kustomization."
  for file in environments/local/namespaces/platform-lab/{namespace,resourcequota,limitrange}.yaml; do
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
  for file in "${standalone[@]}" environments/local/{access,*/access,*/namespace}.yaml; do
    printf '%s\n' '---'
    cat "$file"
  done | manifest_array | ruby scripts/check-rbac.rb project "v${version%.*}"
  validate_resources "${standalone[@]}"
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
    if [[ -f "$chart/.gitkeep" && $(find "$chart" -mindepth 1 -maxdepth 1 -print) == "$chart/.gitkeep" ]]; then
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

# Close typed CRD objects for Kubeconform. Only extract the kinds we use.
crd_schemas() {
  ruby -ryaml -rjson -e '
      def strict(schema)
        if schema["properties"] && !schema["x-kubernetes-preserve-unknown-fields"]
          schema["additionalProperties"] = false unless schema.key?("additionalProperties")
          schema["properties"].each_value { |field| strict(field) }
        end
        strict(schema["items"]) if schema["items"]
      end
      YAML.load_stream(STDIN.read).each do |doc|
        next unless doc && doc["kind"] == "CustomResourceDefinition"
        crd = doc.fetch("spec")
        crd.fetch("versions").select { |v| v["served"] }.each do |v|
          schema = v.fetch("schema").fetch("openAPIV3Schema")
          strict(schema)
          kind = crd.fetch("names").fetch("kind").downcase
          next unless ARGV.drop(1).include?(kind)
          File.write("#{ARGV[0]}/#{kind}-#{v.fetch("name")}.json", JSON.generate(schema))
        end
      end
    ' "$work" "$@"
}

# Use the same archive for manual CRD bootstrap and offline schema checks.
fetch_sealed_chart() {
  local app release digest
  app=$(yaml_json environments/local/applications/sealed-secrets.yaml)
  release=$(jq -er '.spec.sources[0].targetRevision | select(test("^[0-9]+[.][0-9]+[.][0-9]+$"))' <<<"$app")
  digest=$(jq -er '.metadata.annotations["project2027.dev/chart-sha256"] | select(test("^[a-f0-9]{64}$"))' <<<"$app")
  curl -fsSL --retry 3 -o "$1" \
    "https://github.com/bitnami/sealed-secrets/releases/download/helm-v$release/sealed-secrets-$release.tgz"
  echo "$digest  $1" | shasum -a 256 -c - >&2
}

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
  helm show crds "$work/chart.tgz" | crd_schemas sealedsecret
  test -s "$work/sealedsecret-v1alpha1.json"
  files=("$work/controller.yaml" environments/local/sealed-secrets/*.yaml observability/prometheus/resources/metrics-auth.yaml)
  validate_resources -schema-location "$work/{{.ResourceKind}}-{{.ResourceAPIVersion}}.json" "${files[@]}"
)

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
    crd_schemas application appproject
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
  validate_resources environments/local/access.yaml
  # The project limits what Argo CD may sync. Kubernetes must independently
  # deny the workload writer access to namespace policy and deletion.
  manifest_array <environments/local/access.yaml |
    jq -e '[.[] | select(.kind=="Role")] | length==1 and
      .[0].metadata.name=="argocd-lab-writer" and .[0].metadata.namespace=="platform-lab" and
      (.[0].rules | all(.[]; (.verbs|sort)==["create","patch","update"]) and
       (map(.resources[])|sort)==["deployments","ingresses","services"])' >/dev/null ||
    die "Check the platform-lab writer Role. Namespace policies are operator-managed."
)

# Validate the files Grafana will actually see across both Argo CD sources.
# Kubernetes schemas treat the embedded dashboard JSON as opaque strings.
check_dashboards() {
  ruby -ryaml -rjson - "$work/resources.json" "$grafana_dir/dashboards" "$work/queries" <<'RUBY'
    resources = JSON.parse(File.read(ARGV[0]))
    maps = resources.select { |r| r["kind"] == "ConfigMap" }.to_h { |r| [r.dig("metadata","name"), r.fetch("data")] }
    grafana = maps.fetch("monitoring-grafana")
    sources = YAML.safe_load(grafana.fetch("datasources.yaml")).fetch("datasources")
    source, loki, tempo = sources
    abort "Check Loki proxy or default data source" unless sources.size == 3 && source["isDefault"] &&
      loki["uid"] == "loki" && loki["type"] == "loki" && loki["access"] == "proxy" &&
      loki["url"] == "http://loki.logging.svc:3100" && loki["isDefault"] == false && loki["editable"] == false
    abort "Check Tempo proxy and correlation links" unless tempo["uid"] == "tempo" &&
      tempo["type"] == "tempo" && tempo["access"] == "proxy" && tempo["url"] == "http://tempo.monitoring.svc:3200" &&
      tempo["isDefault"] == false && tempo["editable"] == false &&
      tempo.dig("jsonData","tracesToLogsV2","datasourceUid") == loki["uid"] &&
      tempo.dig("jsonData","tracesToMetrics","datasourceUid") == source["uid"] &&
      loki.dig("jsonData","derivedFields",0,"datasourceUid") == tempo["uid"]
    abort "Check Prometheus UID or internal URL" unless source["uid"] == "prometheus" &&
      source["url"] == "http://lab-prometheus.monitoring.svc:9090" && source["access"] == "proxy"
    pod = resources.find { |r| r["kind"] == "Deployment" && r.dig("metadata","name") == "monitoring-grafana" }.dig("spec","template","spec")
    mounts = pod.fetch("containers").find { |c| c["name"] == "grafana" }.fetch("volumeMounts")
    providers = YAML.safe_load(grafana.fetch("dashboardproviders.yaml")).fetch("providers")
    dashboards = providers.flat_map do |provider|
      abort "Expected read-only dashboard provider" unless provider["allowUiUpdates"] == false && provider["type"] == "file"
      mount = mounts.find { |m| m["mountPath"] == provider.dig("options","path") && !m["subPath"] }
      volume = pod.fetch("volumes").find { |v| v["name"] == mount.fetch("name") }
      configs = volume.dig("projected","sources") || [volume]
      configs.flat_map do |config|
        data = maps.fetch(config.fetch("configMap").fetch("name"))
        data.values.map { |json| JSON.parse(json) }
      end
    end
    uids = dashboards.map { |d| d.fetch("uid") }
    abort "Invalid or duplicate dashboard UID" unless uids.uniq == uids && uids.all? { |u| u.match?(/\A[\w-]{1,40}\z/) }
    queries = []
    %w[platform slo security].each do |name|
      board = dashboards.find { |d| d["uid"] == "project2027-#{name}" }
      abort "Missing or stale #{name}" unless board == JSON.parse(File.read(File.join(ARGV[1], "#{name}.json")))
      if name == "slo"
        service = board.fetch("templating").fetch("list").first
        abort "Check SLO filter" unless service["name"] == "service" && service["type"] == "query" &&
          service["query"] == 'label_values(service_window:slo_coverage:ratio{window="24h"}, service)'
      end
      abort "Broken dashboard link" unless board.fetch("links").all? { |l| uids.include?(l.fetch("url").sub(%r{\A/d/}, "")) }
      panels = board.fetch("panels")
      ids = panels.map { |p| p.fetch("id") }
      abort "Check dashboard structure" unless board["editable"] == false && board["schemaVersion"] == 39 &&
        !board.fetch("title").empty? && ids.uniq == ids && panels.any? { |p| p["type"] != "row" }
      panels.reject { |p| p["type"] == "row" }.each do |panel|
        targets = panel.fetch("targets")
        abort "Invalid panel #{panel["id"]}" unless !panel.fetch("title").empty? && !targets.empty? &&
          %w[stat gauge timeseries table].include?(panel["type"]) && panel.dig("fieldConfig","defaults","unit") &&
          targets.map { |t| t.fetch("refId") }.uniq.size == targets.size
        targets.each do |target|
          expr = target.fetch("expr")
          if name == "security" && panel.dig("datasource","uid") == "loki"
            abort "Unexpected security selector" unless expr.include?('{cluster="project2027",source=') &&
              panel.dig("datasource","type") == "loki" && target["datasource"] == panel["datasource"]
            next
          end
          if name == "slo"
            abort "SLO query ignores service" unless expr.include?('service="${service}"')
            expr = expr.gsub('${service}', service.fetch("current").fetch("value"))
          end
          queries << expr.tr("\n"," ").gsub("$__rate_interval","2m").gsub(/\$\{(?:namespace|node|workload):regex\}/,".+")
        end
      end
      expected = {"type"=>"prometheus","uid"=>source["uid"]}
      refs = panels.reject { |p| p["type"] == "row" } + board.fetch("templating").fetch("list")
      if name == "security"
        abort "Review security data sources" unless refs.all? { |r| [expected,{"type"=>"loki","uid"=>"loki"}].include?(r["datasource"]) }
        next
      end
      abort "Invalid dashboard data source" unless refs.all? { |r| r["datasource"] == expected } &&
        panels.flat_map { |p| p.fetch("targets",[]) }.all? { |t| t.fetch("datasource",expected) == expected }
    end
    puts "#{uids.size} mounted dashboards, #{queries.size} project queries"
    File.write(ARGV[2], queries.join("\n") + "\n")
RUBY
}

# Both tools come from the same releases as the running stack.
check_rules() {
  local platform checksum archive release am_checksum
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64)
      platform=darwin-arm64
      checksum=9b104a44c145964e774e03a846a81a7021afc2647410a8d486119ca72e8523df
      am_checksum=c4d75dabccde271a4cb9d1df07386776070c0c60bc4e3e9888278067bba43455
      ;;
    Linux-x86_64)
      platform=linux-amd64
      checksum=9a73a05033c76ccec9dba2285eabdd897d347186908fa79417356f915fdb9427
      am_checksum=626bb9ae4486e14044705a6d6a0394f2ad8e3bf40df918f18f15b3d3775aa069
      ;;
    *) die "Verify and pin a promtool archive for this platform first." ;;
  esac
  release=3.17.0
  grep -q "prometheus/prometheus:v$release-" "$work/render.yaml" || die "Update promtool with the Prometheus image."
  archive="prometheus-$release.$platform"
  curl -fsSL --retry 3 "https://github.com/prometheus/prometheus/releases/download/v$release/$archive.tar.gz" -o "$work/tool.tgz"
  echo "$checksum  $work/tool.tgz" | shasum -a 256 -c -
  tar -xzf "$work/tool.tgz" -C "$work" "$archive/promtool"
  "$work/$archive/promtool" check rules "$work/rules.yaml"
  # Run deterministic fixtures against only the rendered project rules.
  local suite
  for suite in alerts slo; do
    jq -e --arg name "project2027-$suite" '[.[] | select(.kind=="PrometheusRule" and .metadata.name==$name
      and .metadata.labels.release=="monitoring")] | select(length==1) | .[0].spec' \
      "$work/resources.json" >"$work/$suite.rules.yaml"
    cp "tests/monitoring/$suite.yaml" "$work/$suite.yaml"
    "$work/$archive/promtool" test rules "$work/$suite.yaml"
  done
  # Parse the expanded queries without contacting a live Prometheus server.
  while IFS= read -r expression; do
    "$work/$archive/promtool" --experimental promql format "$expression" >/dev/null
  done <"$work/queries"

  release=0.35.1
  archive="alertmanager-$release.$platform"
  jq -e --arg name "$(alert_policy_name)" --arg version "v$release-" '
    [.[] | select(.kind=="Alertmanager") | .spec] | length==1 and
    .[0].configSecret==$name and .[0].alertmanagerConfiguration==null and
    (.[0].image | contains("alertmanager:"+$version))' "$work/resources.json" >/dev/null ||
    die "Check the routing Secret digest and Alertmanager version."
  curl -fsSL --retry 3 "https://github.com/prometheus/alertmanager/releases/download/v$release/$archive.tar.gz" -o "$work/am.tgz"
  echo "$am_checksum  $work/am.tgz" | shasum -a 256 -c -
  tar -xzf "$work/am.tgz" -C "$work" "$archive/amtool"
  local amtool="$work/$archive/amtool" receiver
  "$amtool" check-config "$ALERT_POLICY"
  # Keep delivery local until real destinations and credential references are reviewed.
  yaml_json "$ALERT_POLICY" | jq -e 'all(.receivers[];keys==["name"])' >/dev/null ||
    die "Review external receivers before enabling notification delivery."
  for receiver in heartbeat local-info platform-warning platform-critical workload-warning workload-critical; do
    case "$receiver" in
      heartbeat) set -- alertname=Watchdog severity=none ;;
      local-info) set -- alertname=CPUThrottlingHigh severity=info namespace=monitoring ;;
      platform-*) set -- alertname=PlatformIssue "severity=${receiver#platform-}" ;;
      workload-*) set -- alertname=WorkloadIssue "severity=${receiver#workload-}" namespace=platform-lab ;;
    esac
    "$amtool" config routes test --config.file="$ALERT_POLICY" --verify.receivers="$receiver" "$@"
  done
}

validate_monitoring() (
  /bin/bash "$ROOT/scripts/helm-cli.sh" check
  require_tools helm tar shasum curl kubeconform kubectl
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  local dir=observability/prometheus grafana_dir=observability/grafana
  # Helm merges files in order. Reject overlapping ownership before rendering.
  ruby -ryaml - "$dir/values.yaml" "$grafana_dir/values.yaml" <<'RUBY'
    # Stack values reuse YAML anchors for shared settings.
    stack, overrides = ARGV.map { |file| YAML.safe_load(File.read(file), aliases: true) }
    abort "Keep Grafana settings in #{ARGV.last} only" if stack.key?("grafana")
    abort "Expected only the grafana subchart in #{ARGV.last}" unless
      overrides.keys == ["grafana"] && overrides["grafana"].is_a?(Hash)
RUBY
  fetch_monitoring_chart "$work/chart.tgz"
  options=(--namespace monitoring --kube-version "$version" -f "$dir/values.yaml" -f "$grafana_dir/values.yaml")
  helm lint "$work/chart.tgz" --strict "${options[@]}"
  helm template monitoring "$work/chart.tgz" "${options[@]}" --skip-crds >"$work/render.yaml"
  helm show crds "$work/chart.tgz" | crd_schemas prometheus alertmanager podmonitor servicemonitor prometheusrule
  curl -fsSL --retry 3 https://raw.githubusercontent.com/traefik/traefik/v3.8.1/docs/content/reference/dynamic-configuration/kubernetes-crd-definition-v1.yml -o "$work/routes.yaml"
  echo "bd5d1fe7fd51d2c16c03fb102b13c83f6e0286d76ab5d0d6d097445c4133a483  $work/routes.yaml" | shasum -a 256 -c -
  crd_schemas middleware <"$work/routes.yaml"
  fetch_sealed_chart "$work/sealed.tgz"
  helm show crds "$work/sealed.tgz" | crd_schemas sealedsecret
  echo '---' >>"$work/render.yaml"
  kubectl kustomize "$dir/resources" | ruby scripts/check-secrets.rb --rendered >>"$work/render.yaml"
  validate_resources -schema-location "$work/{{.ResourceKind}}-{{.ResourceAPIVersion}}.json" \
    "$work/render.yaml" environments/local/monitoring/*.yaml
  manifest_array <environments/local/monitoring/access.yaml |
    jq -e '
      # The Operator checks status permissions before it creates any StatefulSets.
      ([.[] | select(.kind=="Role" and .metadata.namespace=="monitoring" and .metadata.name=="lab-operator") |
        .rules[] | select((.apiGroups|index("monitoring.coreos.com")) and (.verbs|index("update"))) |
        .resources[] | select(endswith("/status"))] | sort) ==
        ["alertmanagerconfigs/status","alertmanagers/status","podmonitors/status","probes/status",
         "prometheuses/status","prometheusrules/status","servicemonitors/status"] and
      all(.[]; .metadata.name!="monitoring-writer" or
      (.metadata.namespace=="monitoring" and
       (if .kind=="Role" then
         [.rules[] | select(.resources==["statefulsets"])]==[
           {apiGroups:["apps"],resources:["statefulsets"],verbs:["create"]},
           {apiGroups:["apps"],resources:["statefulsets"],resourceNames:["tempo"],verbs:["patch","update"]}] and
         [.rules[] | select(.resources==["sealedsecrets"])]==[
           {apiGroups:["bitnami.com"],resources:["sealedsecrets"],verbs:["create"]},
           {apiGroups:["bitnami.com"],resources:["sealedsecrets"],resourceNames:["metrics-auth"],verbs:["patch","update"]}] and
         all(.rules[] | select(.resources!=["statefulsets"] and .resources!=["sealedsecrets"]); (.verbs|sort)==["create","patch","update"] and
          all(.resources[]; IN("services","configmaps","serviceaccounts","deployments","daemonsets","ingresses",
            "networkpolicies","middlewares","prometheuses","alertmanagers","servicemonitors","podmonitors","prometheusrules")))
        else .kind=="RoleBinding" and .roleRef.kind=="Role" and .roleRef.name=="monitoring-writer" and
          .subjects==[{kind:"ServiceAccount",name:"argocd-application-controller",namespace:"argocd"}] end)))' >/dev/null ||
    die "Review Operator status and monitoring writer permissions."
  # Bind both sources and the allowed destination. No cluster objects,
  # Helm-generated Secrets, delete permissions or public Services.
  yaml_json environments/local/applications/monitoring.yaml |
    jq -e --argjson project "$(yaml_json environments/local/projects/monitoring.yaml)" \
      --arg stack "$dir" --arg grafana "$grafana_dir" '
      .metadata.name=="monitoring" and .metadata.namespace=="argocd" and
      .operation==null and (.metadata.finalizers|length)==0 and .spec.project=="monitoring" and
      .spec.source==null and (.spec.sources|length)==2 and
      .spec.sources[0]=={repoURL:"https://prometheus-community.github.io/helm-charts",
        chart:"kube-prometheus-stack", targetRevision:.spec.sources[0].targetRevision,
        helm:{releaseName:"monitoring",skipCrds:true,
          valueFiles:([$stack,$grafana] | map("$values/"+.+"/values.yaml"))}} and
      .spec.sources[1]=={repoURL:"https://github.com/taiwoakinbolaji/project2027.git",
        targetRevision:"main",ref:"values",path:($stack+"/resources")} and
      .spec.destination=={server:"https://kubernetes.default.svc",namespace:"monitoring"} and
      $project.metadata.namespace=="argocd" and $project.metadata.name=="monitoring" and
      $project.spec.sourceRepos==[.spec.sources[].repoURL] and $project.spec.destinations==[.spec.destination] and
      $project.spec.clusterResourceWhitelist==[] and
      .spec.syncPolicy.automated=={enabled:true,selfHeal:true,prune:false,allowEmpty:false} and
      .spec.syncPolicy.retry=={limit:3,backoff:{duration:"5s",factor:2,maxDuration:"20s"}} and
      (.spec.syncPolicy.syncOptions|sort)==["Delete=false","FailOnSharedResource=true","Prune=false"]
    ' >/dev/null || die "Check the monitoring project and delivery policy."
  scan_render monitoring <"$work/render.yaml"
  manifest_array <"$work/render.yaml" >"$work/resources.json"
  ruby scripts/check-rbac.rb monitoring <"$work/resources.json"
  jq -e --argjson project "$(yaml_json environments/local/projects/monitoring.yaml)" '
    (map({group:(.apiVersion|split("/")|if length==1 then "" else .[0] end),kind:.kind})|unique)
      == ($project.spec.namespaceResourceWhitelist|unique) and
    all(.[]; .metadata.namespace=="monitoring" and
      (.kind|IN("ConfigMap","ServiceAccount","Service","Deployment","DaemonSet","Ingress","NetworkPolicy",
      "Middleware","Prometheus","Alertmanager","ServiceMonitor","PodMonitor","PrometheusRule","SealedSecret")) and
      (if .kind=="SealedSecret" then .metadata.name=="metrics-auth" and
        .metadata.annotations["argocd.argoproj.io/sync-options"]=="Prune=false,Delete=false"
       else .metadata.annotations["argocd.argoproj.io/sync-options"]==null end) and
      (if .kind=="Service" then (.spec.type//"ClusterIP")=="ClusterIP" and (.spec.externalIPs|length)==0
       elif .kind=="Ingress" then .spec.ingressClassName=="traefik" and ([.spec.tls[]|.hosts[0]]==[.spec.rules[].host]) and
         all(.spec.tls[]; (.hosts|length)==1 and .secretName==((.hosts[0]|split(".")[0])+"-managed-tls")) and
         .metadata.annotations["traefik.ingress.kubernetes.io/router.entrypoints"]=="websecure" and
         (if .metadata.name=="metrics" then
           .metadata.annotations["traefik.ingress.kubernetes.io/router.middlewares"]=="monitoring-metrics-auth@kubernetescrd"
         else .metadata.name=="grafana" and [.spec.rules[].host]==["grafana.localhost"] end)
       elif .kind=="Middleware" then .spec.basicAuth.secret=="metrics-auth"
       elif .kind=="Prometheus" then .spec.retention=="3d" and .spec.retentionSize=="3GB" and
         .spec.storage.volumeClaimTemplate.spec.storageClassName=="local-path" and .spec.scrapeInterval=="30s"
       else true end)) and
    ([.[]|select(.kind=="Ingress")|.spec.rules[].host]|sort)==["alertmanager.localhost","grafana.localhost","prometheus.localhost"] and
    ([.[]|select(.kind=="DaemonSet" and .metadata.name=="monitoring-prometheus-node-exporter")
      |.spec.template.spec.containers[]|select(.name=="node-exporter")|.args[]
      |select(startswith("--collector.textfile.directory="))]
      ==["--collector.textfile.directory=/host/root/var/lib/project2027-backup"]) and
    ([..|strings|select(startswith("--prometheus-config-reloader="))]|length==1 and all(.[];test("@sha256:[a-f0-9]{64}$"))) and
    ([..|objects|.image? // empty]|length==7 and all(.[];test("@sha256:[a-f0-9]{64}$")))
  ' "$work/resources.json" >/dev/null || die "Review rendered monitoring names, permissions, ingress, images and storage."
  jq '{groups:[.[]|select(.kind=="PrometheusRule")|.spec.groups[]]} | select(.groups|length>0)' -e \
    "$work/resources.json" >"$work/rules.yaml"
  check_dashboards
  check_rules
)

# Validate the chart's actual ConfigMap with the binary it ships, never latest.
# Only the archive for the current runner is downloaded. Nothing is installed.
validate_logging() (
  /bin/bash "$ROOT/scripts/helm-cli.sh" check
  require_tools helm curl shasum unzip tar kubeconform
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64)
      platform=darwin-arm64
      tempo_sha=71b902784f5e711c70bdf125677c7117298f9b3be0c778342a456343528e242f
      loki_sha=2d5330e71528e27b05e455f1436692f1619cffd5e66945c02c8c4a6c2e9b7c41
      alloy_sha=fd6448dd8a84e2ff1a931da81de3e7bb2d9eeb2202a482f3981a9bf90f53cd75
      ;;
    Linux-x86_64)
      platform=linux-amd64
      tempo_sha=93a1ee385673eb9b9bfc1a02c7ca63493364b68f17418fb428a701f43b504b2b
      loki_sha=85063c20203a7c1f24c2eaab3b057ae088a849118a1ee7828351785ce195af79
      alloy_sha=4f29754be839b01d336fc5cc1432a78f8e8c1dc6b827cc92d9f5adfcea5a7863
      ;;
    *) die "Verify logging validator checksums for this platform first." ;;
  esac
  validate_resources environments/local/logging/*.yaml
  # Policies precede both charts and remain outside their write permissions.
  ruby -ryaml -r ./scripts/network-policy -e '
    objects = ARGV.flat_map { |file| YAML.load_stream(File.read(file)) }
    NetworkPolicy.check(objects, "logging")
  ' environments/local/logging/*.yaml
  logging_project=$(yaml_json environments/local/projects/logging.yaml)
  jq -e '
    .metadata.name=="logging" and .metadata.namespace=="argocd" and
    .spec.destinations==[{server:"https://kubernetes.default.svc",namespace:"logging"}] and
    .spec.sourceRepos==["https://grafana-community.github.io/helm-charts","https://grafana.github.io/helm-charts",
      "https://github.com/taiwoakinbolaji/project2027.git"] and .spec.clusterResourceWhitelist==[] and
    (.spec.namespaceResourceWhitelist|map([.group,.kind])|sort)==
      [["","ConfigMap"],["","Service"],["","ServiceAccount"],["apps","DaemonSet"],["apps","StatefulSet"]]
  ' <<<"$logging_project" >/dev/null || die "Check logging AppProject boundaries."
  # K3s owns the ingress controller. Constrain its embedded Helm overrides
  # independently of the two Argo CD projects.
  ruby -ryaml -e '
    cfg = YAML.safe_load(File.read(ARGV[0]))
    v = YAML.safe_load(cfg.fetch("spec").fetch("valuesContent"))
    t = v.fetch("tracing")
    f = v.fetch("accessLog").fetch("fields")
    abort "Review ingress telemetry and privacy" unless cfg["kind"]=="HelmChartConfig" &&
      cfg["metadata"]=={"name"=>"traefik","namespace"=>"kube-system"} &&
      t.dig("otlp","http","endpoint")=="http://alloy.logging.svc:4318/v1/traces" &&
      t.dig("otlp","enabled") && t.dig("otlp","http","enabled") && t["serviceName"]=="traefik" &&
      t.values_at("capturedRequestHeaders","capturedResponseHeaders","safeQueryParams")==[[],[],[]] &&
      f["defaultMode"]=="drop" && f.dig("headers","defaultMode")=="drop" &&
      f.dig("queryParameters","defaultMode")=="drop" && f["names"].keys.sort==%w[DownstreamStatus Duration span_id trace_id]
  ' environments/local/traefik.yaml

  for name in loki alloy tempo; do
    project=$logging_project
    namespace=logging
    if [[ $name == tempo ]]; then
      org=grafana-community
      namespace=monitoring
      project=$(yaml_json environments/local/projects/tempo.yaml)
      jq -e '
        .metadata.name=="tempo" and .metadata.namespace=="argocd" and
        .spec.destinations==[{server:"https://kubernetes.default.svc",namespace:"monitoring"}] and
        .spec.sourceRepos==["https://grafana-community.github.io/helm-charts","https://github.com/taiwoakinbolaji/project2027.git"] and
        .spec.clusterResourceWhitelist==[] and (.spec.namespaceResourceWhitelist|map([.group,.kind])|sort)==
          [["","ConfigMap"],["","Service"],["","ServiceAccount"],["apps","StatefulSet"]]
      ' <<<"$project" >/dev/null || die "Check Tempo AppProject boundaries."
    elif [[ $name == loki ]]; then
      org=grafana-community
      checksum=$loki_sha
    else
      org=grafana
      checksum=$alloy_sha
    fi
    app=$(yaml_json "environments/local/applications/$name.yaml")
    chart=$(jq -er '.spec.sources[0].targetRevision | select(test("^[0-9]+[.][0-9]+[.][0-9]+$"))' <<<"$app")
    digest=$(jq -er '.metadata.annotations["project2027.dev/chart-sha256"]|select(test("^[a-f0-9]{64}$"))' <<<"$app")
    values="observability/$name/values.yaml"
    jq -e --argjson project "$project" --arg name "$name" --arg org "$org" --arg values "$values" '
      .metadata.name==$name and .metadata.namespace=="argocd" and .operation==null and
      (.metadata.finalizers|length)==0 and .spec.project==$project.metadata.name and .spec.source==null and
      .spec.destination==$project.spec.destinations[0] and .spec.sources==[
        {repoURL:("https://"+$org+".github.io/helm-charts"),chart:$name,targetRevision:.spec.sources[0].targetRevision,
         helm:{releaseName:$name,skipCrds:true,valueFiles:[("$values/"+$values)]}},
        {repoURL:$project.spec.sourceRepos[-1],ref:"values",targetRevision:"main"}] and
      .spec.syncPolicy.automated=={enabled:true,selfHeal:true,prune:false,allowEmpty:false} and
      (.spec.syncPolicy.syncOptions|sort)==["Delete=false","FailOnSharedResource=true","Prune=false"]
    ' <<<"$app" >/dev/null || die "Check delivery policy for $name."
    archive="$work/$name.tgz"
    curl -fsSL --retry 3 "https://github.com/$org/helm-charts/releases/download/$name-$chart/$name-$chart.tgz" -o "$archive"
    echo "$digest  $archive" | shasum -a 256 -c -
    options=(--namespace "$namespace" --kube-version "$version" -f "$values")
    helm lint "$archive" --strict "${options[@]}"
    helm template "$name" "$archive" "${options[@]}" --skip-crds >"$work/render.yaml"
    validate_resources "$work/render.yaml"
    scan_render "$name" <"$work/render.yaml"
    manifest_array <"$work/render.yaml" >"$work/items.json"
    ruby scripts/check-rbac.rb "$name" <"$work/items.json"
    jq -e --arg name "$name" --arg ns "$namespace" '
      all(.[]; .metadata.namespace==$ns and
        (if .kind=="ServiceAccount" then .automountServiceAccountToken==false
         elif .kind=="Service" then (.spec.type // "ClusterIP")=="ClusterIP" and .spec.externalIPs==null
         else (.kind=="ConfigMap" or .kind=="StatefulSet" or .kind=="DaemonSet") end)) and
      ([.[]|select(.spec.template)] | length==1 and (.[0] |
        .metadata.name==$name and .spec.template.metadata.labels["app.kubernetes.io/name"]==$name and
        (if $name!="alloy" then .kind=="StatefulSet" and .spec.replicas==1 and
          .spec.persistentVolumeClaimRetentionPolicy.whenDeleted!="Delete" and
          .spec.persistentVolumeClaimRetentionPolicy.whenScaled!="Delete" and
          .spec.volumeClaimTemplates[0].spec.storageClassName=="local-path" and
          .spec.volumeClaimTemplates[0].spec.resources.requests.storage=="5Gi"
        else .kind=="DaemonSet" end) and
        (.spec.template.spec | .serviceAccountName==$name and .securityContext.runAsNonRoot and
          (.hostNetwork!=true and .hostPID!=true and .automountServiceAccountToken!=true) and
          (.initContainers|length)==0 and (.containers|length)==1 and
          ([.volumes[]?.hostPath.path|select(.)]|sort)==
            (if $name!="alloy" then [] else ["/var/lib/project2027-alloy","/var/log/pods"] end) and
          (.containers[0] | (.image|test("^docker[.]io/grafana/"+$name+
            (if $name=="tempo" then ":[0-9]+[.][0-9]+[.][0-9]+" else "" end)+"@sha256:[a-f0-9]{64}$")) and
            .securityContext.readOnlyRootFilesystem and .securityContext.allowPrivilegeEscalation==false and
            .securityContext.capabilities.drop==["ALL"] and .readinessProbe and .livenessProbe and
            ($name!="alloy" or any(.volumeMounts[]; .name=="pods" and .readOnly==true))))))
    ' "$work/items.json" >/dev/null || die "Review $name pod, access, storage or service changes."
    release=$(helm show chart "$archive" | ruby -ryaml -e 'puts YAML.safe_load(STDIN.read).fetch("appVersion").delete_prefix("v")')
    [[ $release =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Unexpected $name version."
    if [[ $name == tempo ]]; then
      jq -e --arg v "$release" '.[]|select(.kind=="StatefulSet")|.spec.template.spec.containers[0].image|
        startswith("docker.io/grafana/tempo:"+$v+"@")' "$work/items.json" >/dev/null
      jq -er '.[]|select(.data["tempo.yaml"])|.data["tempo.yaml"]' "$work/items.json" >"$work/tempo.yaml"
      yaml_json "$work/tempo.yaml" | jq -e '
        .target=="all" and .storage.trace=={backend:"local",local:{path:"/var/tempo/traces"},wal:{path:"/var/tempo/wal"}} and
        .metrics_generator==null and
        .distributor.receivers=={otlp:{protocols:{grpc:{endpoint:"0.0.0.0:4317"}}}} and
        .backend_scheduler.provider.compaction.compaction.block_retention=="72h" and
        .backend_worker.compaction.block_retention=="72h"' >/dev/null || die "Check Tempo storage or receivers."
      file="tempo_${release}_${platform/-/_}.tar.gz"
      curl -fsSL --retry 3 "https://github.com/grafana/tempo/releases/download/v$release/$file" -o "$work/$file"
      echo "$tempo_sha  $work/$file" | shasum -a 256 -c -
      tar -xzf "$work/$file" -C "$work" tempo
      "$work/tempo" -config.file="$work/tempo.yaml" -config.verify=true
      continue
    fi
    bin="$name-$platform"
    curl -fsSL --retry 3 "https://github.com/grafana/$name/releases/download/v$release/$bin.zip" -o "$work/$bin.zip"
    echo "$checksum  $work/$bin.zip" | shasum -a 256 -c -
    unzip -p "$work/$bin.zip" "$bin" >"$work/$bin"
    chmod u+x "$work/$bin"
    if [[ $name == loki ]]; then
      jq -er '.[]|select(.data["config.yaml"])|.data["config.yaml"]' "$work/items.json" >"$work/config.yaml"
      "$work/$bin" -config.file="$work/config.yaml" -verify-config
    else
      jq -er '.[]|select(.data["config.alloy"])|.data["config.alloy"]' "$work/items.json" >"$work/config.alloy"
      "$work/$bin" validate "$work/config.alloy"
      "$work/$bin" validate observability/security/audit.alloy
      jq -e '.[] | select(.kind=="Service" and .metadata.name=="alloy") |
        ([.spec.ports[]|[.port,.targetPort]]|sort)==[[4317,4317],[4318,4318],[12345,12345]]' "$work/items.json" >/dev/null
      for endpoint in 0.0.0.0:4317 0.0.0.0:4318 tempo.monitoring.svc:4317 loki.logging.svc:3100; do
        grep -Fq "$endpoint" "$work/config.alloy" || die "Missing Alloy endpoint $endpoint."
      done
    fi
  done
)

# Explicit live inspection only. CI never invokes this target or uses a cluster.
live_client() {
  CONFIG="$HOME/.kube/$LAB.yaml"
  export KUBECONFIG="$CONFIG"
  make status >/dev/null
  [[ $(lab_kubectl config current-context) == "$KUBE_CONTEXT" ]] || die "Check the dedicated kubeconfig."
}

image_inventory() {
  live_client
  lab_kubectl get nodes -o custom-columns=NODE:.metadata.name,OS:.status.nodeInfo.operatingSystem,ARCH:.status.nodeInfo.architecture
  lab_kubectl get pods -A -o json | jq -r '
    .items[] as $p | $p.status as $s |
    ($p.spec | (.initContainers[]?, .containers[]?, .ephemeralContainers[]?)) as $c |
    ([$s | (.initContainerStatuses[]?, .containerStatuses[]?, .ephemeralContainerStatuses[]?) |
      select(.name==$c.name)][0]) as $status |
    [$p.metadata.namespace, ($p.metadata.ownerReferences[0].name // $p.metadata.name),
     $p.spec.nodeName, $c.name, $c.image, $status.image, $status.imageID] | @tsv' | sort -u
  docker --context "$DOCKER_NAME" ps --filter "name=k3d-$LAB-" -q |
    while read -r id; do
      docker --context "$DOCKER_NAME" inspect --format '{{.Name}} {{.Config.Image}} {{.Image}}' "$id"
    done
}

pod_security() {
  local ns level running minor="v${version%.*}"
  live_client
  running=$(lab_kubectl version -o json | jq -er '.serverVersion.gitVersion')
  [[ $running == "$minor".* ]] || die "Review the PSA pin for $running before testing $minor."
  log "Current admission labels on $running"
  lab_kubectl get ns -o json | jq -r '.items[] |
    [.metadata.name, (.metadata.labels | to_entries | map(select(.key|startswith("pod-security.kubernetes.io/")) |
    (.key|split("/")|last)+"="+.value) | join(" "))] | @tsv'

  # Select fields explicitly. Do not log environment variables, commands,
  # arbitrary annotations or complete Pod objects.
  log "Workload, container, observed UID:GID (or requested), privileged, escalation, read-only root, seccomp, drop/add, host access"
  lab_kubectl get deploy,sts,ds,job,cronjob,pods -A -o json | jq -r '
    def flag: if . == null then "-" else tostring end;
    .items[] as $o |
    ($o.spec.jobTemplate.spec.template.spec // $o.spec.template.spec // $o.spec) as $p |
    ($p.containers + $p.initContainers + $p.ephemeralContainers)[] as $c |
    (($p.securityContext // {}) + ($c.securityContext // {})) as $s |
    ([$o.status | (.containerStatuses + .initContainerStatuses + .ephemeralContainerStatuses)[]? |
       select(.name==$c.name) | .user.linux][0]) as $user |
    [$o.metadata.namespace+"/"+$o.kind+"/"+$o.metadata.name,$c.name,
     (if $user then "\($user.uid):\($user.gid)" else "spec=\($s.runAsUser|flag):\($s.runAsGroup|flag)" end),
     ($s.privileged|flag),($s.allowPrivilegeEscalation|flag),($s.readOnlyRootFilesystem|flag),
     ($s.seccompProfile.type//"-"),(($s.capabilities.drop//[])|join(","))+"/"+(($s.capabilities.add//[])|join(",")),
     (["hostNetwork","hostPID","hostIPC"] | map(select(. as $key | $p[$key])) | join(",")),
     ([$c.ports[]?.hostPort | select(.!=null) | tostring] | join(",")),
     ([$c.volumeMounts[]? as $m | $p.volumes[]? | select(.name==$m.name and .hostPath) |
       .hostPath.path + (if $m.readOnly then ":ro" else ":rw" end)] | join(","))] | @tsv'
  log "Compatibility warnings for existing Pods only. No labels are saved."
  for ns in platform-lab argocd sealed-secrets logging monitoring; do
    for level in baseline restricted; do
      # Never propose a lower level for an already Restricted namespace.
      if [[ $level == baseline && ($ns == sealed-secrets || $ns == platform-lab) ]]; then continue; fi
      log "$ns $level:$minor"
      lab_kubectl label namespace "$ns" --overwrite --dry-run=server \
        "pod-security.kubernetes.io/enforce=$level" "pod-security.kubernetes.io/enforce-version=$minor" >/dev/null
    done
  done
}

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
  crd_schemas certificate clusterissuer <"$work/crds.yaml"
  validate_resources -schema-location "$work/{{.ResourceKind}}-{{.ResourceAPIVersion}}.json" \
    "$work/workloads.yaml" "$work/access.yaml" "$base"/*.yaml "$base"/certificates/*.yaml
  ruby scripts/check-certificates.rb "$work/pods.json"
)

certificate_status() {
  live_client
  require_tools openssl
  local ns name secret cert served anchor="$HOME/.config/project2027/project2027-ca.crt"
  lab_kubectl -n cert-manager get deployments
  lab_kubectl -n cert-manager get deployments -o json |
    jq -e '(.items|length)==3 and all(.items[];.status.availableReplicas==1)' >/dev/null || die "Inspect cert-manager Pods."
  lab_kubectl get clusterissuer project2027
  lab_kubectl get clusterissuer project2027 -o json |
    jq -e 'any(.status.conditions[];.type=="Ready" and .status=="True")' >/dev/null || die "Issuer is not ready."
  lab_kubectl get certificates -A -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,START:.status.notBefore,END:.status.notAfter,RENEW:.status.renewalTime,REVISION:.status.revision'
  lab_kubectl -n cert-manager get secret project2027-ca -o 'jsonpath={.data.tls\.crt}' |
    openssl base64 -d -A | cmp -s - "$anchor" || die "Signing CA differs from the approved client anchor."
  openssl x509 -in "$anchor" -noout -subject -dates -fingerprint -sha256 -checkend 15552000
  lab_kubectl -n cert-manager get secret cert-manager-webhook-ca -o 'jsonpath={.data.ca\.crt}' |
    openssl base64 -d -A | openssl x509 -noout -subject -enddate -checkend 1209600
  for name in grafana prometheus alertmanager argocd; do
    ns=monitoring
    if [[ $name == argocd ]]; then ns=argocd; fi
    secret=$(lab_kubectl -n "$ns" get certificate "$name" -o json |
      jq -er 'select(any(.status.conditions[]; .type=="Ready" and .status=="True")) | .spec.secretName')
    # shellcheck disable=SC2016 # Go template variables belong to kubectl.
    [[ $(lab_kubectl -n "$ns" get secret "$secret" -o go-template='{{.type}} {{range $k,$v:=.data}}{{$k}} {{end}}') == "kubernetes.io/tls ca.crt tls.crt tls.key " ]] ||
      die "Check $ns/$secret type and keys."
    cert=$(lab_kubectl -n "$ns" get secret "$secret" -o 'jsonpath={.data.tls\.crt}' | openssl base64 -d -A)
    openssl verify -trusted "$anchor" -verify_hostname "$name.localhost" -purpose sslserver <<<"$cert"
    openssl x509 -noout -issuer -serial -ext subjectAltName -checkend 1209600 <<<"$cert"
    ruby -ropenssl -e '
      ca, leaf = [File.read(ARGV.first), STDIN.read].map { |pem| OpenSSL::X509::Certificate.new(pem) }
      abort "Review CA or leaf lifetime" unless leaf.not_after < ca.not_after &&
        leaf.not_before >= ca.not_before && leaf.not_after - leaf.not_before == 90 * 86400
    ' "$anchor" <<<"$cert"
    if [[ $1 == verify-https ]]; then
      served=$(openssl s_client -connect 127.0.0.1:8443 -servername "$name.localhost" -verify_return_error \
        -verify_hostname "$name.localhost" -CAfile "$anchor" </dev/null | openssl x509)
      [[ $served == "$cert" ]] || die "Traefik or Argo CD has not reloaded $secret."
    fi
  done
}

shopt -s nullglob
case "${1:-}" in
  validate-secrets | sealed-secrets-crd) sealed_chart "$1" ;;
  cert-manager-bootstrap | render-cert-manager | validate-cert-manager) cert_manager "$1" ;;
  certificate-status | verify-https) certificate_status "$1" ;;
  validate-events)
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
    ;;
  validate-kubernetes) validate_kubernetes ;;
  image-inventory) image_inventory ;;
  pod-security) pod_security ;;
  validate-argocd) validate_argocd ;;
  validate-monitoring) validate_monitoring ;;
  validate-logging) validate_logging ;;
  validate-helm | render-helm) helm_charts "$1" ;;
  *) die "Unknown manifest target. Run make help-all." ;;
esac
