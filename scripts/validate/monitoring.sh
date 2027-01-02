#!/bin/bash
# Validate the monitoring charts, permissions, dashboards and alert rules.
set -euo pipefail

# shellcheck source=scripts/validate/shared.sh
source "$(dirname "${BASH_SOURCE[0]}")/shared.sh"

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
  helm show crds "$work/chart.tgz" | crd_schemas "$work" prometheus alertmanager podmonitor servicemonitor prometheusrule
  curl -fsSL --retry 3 https://raw.githubusercontent.com/traefik/traefik/v3.8.1/docs/content/reference/dynamic-configuration/kubernetes-crd-definition-v1.yml -o "$work/routes.yaml"
  echo "bd5d1fe7fd51d2c16c03fb102b13c83f6e0286d76ab5d0d6d097445c4133a483  $work/routes.yaml" | shasum -a 256 -c -
  crd_schemas "$work" middleware <"$work/routes.yaml"
  fetch_sealed_chart "$work/sealed.tgz"
  helm show crds "$work/sealed.tgz" | crd_schemas "$work" sealedsecret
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

validate_monitoring
