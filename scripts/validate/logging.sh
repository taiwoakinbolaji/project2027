#!/bin/bash
# Validate Loki, Alloy, Tempo and the ingress telemetry that feeds them.
set -euo pipefail

# shellcheck source=scripts/validate/shared.sh
source "$(dirname "${BASH_SOURCE[0]}")/shared.sh"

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

validate_logging
