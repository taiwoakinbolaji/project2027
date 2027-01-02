#!/bin/bash
# Inspect metrics, logging and tracing on the running lab.
set -euo pipefail
umask 077

# shellcheck source=scripts/live.sh
source "$(dirname "${BASH_SOURCE[0]}")/live.sh"

# Printing the pinned CRDs is offline with respect to Kubernetes. The caller
# explicitly reviews and applies them separately from the chart resources.
if [[ $1 == monitoring-crds ]]; then
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  fetch_monitoring_chart "$work/stack.tgz"
  helm show crds "$work/stack.tgz"
  exit
fi

make status >/dev/null

grafana_health() {
  api grafana "/api/datasources/uid/$1/health" |
    jq -er --arg uid "$1" 'select(.status=="OK") | "Grafana → \($uid) OK"' ||
    die "Grafana → $1 failed. For HTTP 401 see docs/runbooks/monitoring.md#recover-grafana-access."
}

# Distinguish first installation from missing jobs after logging is registered.
logging_enabled() {
  local registered
  registered=$(lab_kubectl -n argocd get applications loki alloy --ignore-not-found -o name) ||
    die "Cannot determine logging Application registration."
  [[ -n $registered ]]
}

check_target_coverage() {
  local nodes=$1 logging=$2 tracing=$3 sealed=$4 security=$5
  jq -er --argjson nodes "$nodes" --argjson logging "$logging" --argjson tracing "$tracing" --argjson sealed "$sealed" \
    --argjson security "$security" '
    .data.activeTargets |
    (sort_by(.labels.job)[] | [.labels.job,.scrapeUrl,.health] | @tsv),
    (group_by(.labels.job) | map({key:.[0].labels.job,value:length}) | from_entries) as $jobs |
    ({"apiserver":1,"kube-state-metrics":1,"node-exporter":$nodes,
      "kubelet":($nodes*2),"lab-prometheus":2,"lab-alertmanager":2,"lab-operator":1,
      "monitoring-grafana":1,"monitoring/argocd":3,"monitoring/traefik":1,"monitoring/cert-manager":3}
      + if $logging then {"monitoring/loki":1,"monitoring/alloy":$nodes} else {} end
      + if $sealed then {"monitoring/sealed-secrets":1} else {} end
      + if $tracing then {"monitoring/tempo":1} else {} end) as $expected |
    if $security and ([.[]|select(.labels.job=="monitoring/security-events")|.labels.sensor] |
        sort != ["audit-reader","falco-pilot"]) then error("Check both security PodMonitor targets")
    elif ($jobs | contains($expected) | not) then error("Check missing jobs or replica counts: \($jobs)")
    elif ([.[] | .labels | select(.job=="kubelet")] | group_by(.node) |
      length!=$nodes or any(.[]; .[0].node==null or (map(.metrics_path)|sort)!=["/metrics","/metrics/cadvisor"]))
      then error("Expected kubelet and cAdvisor metrics for each node")
    elif (unique_by(.scrapeUrl)|length)!=length then error("Duplicate scrape URLs")
    elif all(.[]; .health=="up") then "\(length) targets up"
    else error("Wait for first scrapes or investigate down targets") end'
}

case "$1" in
  logging-init)
    # Keep position files when a pod rolls. Never take ownership of existing data.
    unset DOCKER_HOST DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH DOCKER_TLS
    lab_kubectl get nodes -o json | jq -er '.items[].metadata.name' |
      while read -r node; do
        [[ $node =~ ^k3d-project2027-(agent|server)-[0-9]+$ ]] || die "Unexpected node: $node"
        docker --context "$DOCKER_NAME" exec "$node" sh -ec '
          dir=/var/lib/project2027-alloy
          test -d /var/log/pods && test ! -L "$dir"
          if [ ! -e "$dir" ]; then
            mkdir -m 0700 "$dir"
            chown 473:0 "$dir"
          fi
          test "$(stat -c %u:%g:%a "$dir")" = 473:0:700 && test -d "$dir"
        ' || die "Check the pod log root and Alloy directory ownership on $node."
        log "Position directory ready on $node"
      done
    ;;
  logging-status)
    lab_kubectl -n argocd get applications loki alloy
    lab_kubectl -n logging get sts,ds,pods,pvc -o wide
    lab_kubectl -n logging get pvc storage-loki-0 -o json |
      jq -e '.status.phase=="Bound"' >/dev/null || die "Loki storage is not Bound."
    nodes=$(lab_kubectl get nodes -o json | jq '.items | length')
    lab_kubectl -n logging get pods -l app.kubernetes.io/name=alloy -o json |
      jq -e --argjson n "$nodes" '
        (.items|length)==$n and ([.items[].spec.nodeName]|unique|length)==$n and
        all(.items[]; any(.status.conditions[]; .type=="Ready" and .status=="True"))
      ' >/dev/null || die "Expected one ready Alloy pod per node."
    lab_kubectl -n logging wait --for=condition=Ready pod/loki-0 --timeout=4s
    # Check actual ingestion rather than inferring it from pod readiness.
    query=$(jq -nr '"sum(increase(loki_distributor_lines_received_total[5m]))" | @uri')
    api prometheus "/api/v1/query?query=$query" |
      jq -er '.data.result[0].value[1] | tonumber | select(.>0) | "Estimated lines received in 5m: \(round)"' ||
      die "No measured ingestion. Allow two scrapes, then inspect logging targets and forwarding."
    ;;
  tracing-status)
    # A provisioned Grafana data source may predate its backend. kubectl
    # can return partial JSON when one of several requested objects is absent.
    lab_kubectl -n argocd get applications tempo alloy monitoring --ignore-not-found -o json |
      jq -er '(["tempo","alloy","monitoring"] - [.items[].metadata.name]) as $missing |
        if ($missing|length)>0 then error("Unregistered Applications: " + ($missing|join(", ")))
        else (.items[] | [.metadata.name,.status.sync.status,.status.health.status] | @tsv),
          (if all(.items[]; .status.sync.status=="Synced" and .status.health.status=="Healthy")
           then "Tracing applications ready" else error("Check sync and health") end) end' ||
      die "Inspect GitOps registration and revisions. See docs/runbooks/tracing.md#install-tracing."
    mon wait --for=condition=Ready pod/tempo-0 --timeout=4s
    mon get pvc storage-tempo-0 -o json | jq -er '.status.phase | select(.=="Bound")' ||
      die "Inspect the Tempo claim and node affinity."
    nodes=$(lab_kubectl get nodes -o json | jq -c '[.items[].metadata.name] | sort')
    lab_kubectl -n logging get endpointslices -l kubernetes.io/service-name=alloy -o json |
      jq -er --argjson nodes "$nodes" '[.items[] | select(([.ports[].port] | contains([4317,4318]))) |
        .endpoints[] | select(.conditions.ready==true) | .nodeName] | unique |
        select(.==$nodes and length>0) | length | "Ready Alloy nodes serving OTLP: \(.)"' || die "Check Alloy ports and ready endpoints."
    grafana_health tempo
    # A fresh matching span proves more than an open socket. Never print payloads.
    query=$(jq -nr '"{ resource.service.name = \"traefik\" }" | @uri')
    now=$(date +%s)
    api grafana "/api/datasources/proxy/uid/tempo/api/search?q=$query&start=$((now - 900))&end=$now&limit=10" |
      jq -er '.traces | length | select(.>0) | "Recent ingress traces (limit 10): \(.)"' ||
      die "No recent match. Check normal ingress traffic, sampling and Alloy exporter counters."
    ;;
  monitoring-alerts)
    # No annotations, raw configuration or receiver credentials in the output.
    api prometheus /api/v1/alerts |
      jq -r '["PROMETHEUS","SEVERITY","STATE","NAMESPACE","RESOURCE"], (.data.alerts[] |
        [.labels.alertname,.labels.severity,.state,(.labels.namespace // "-"),
        (.labels | .pod // .name // .service // .node // .job // "-")]) | @tsv'
    api alertmanager /api/v2/alerts |
      jq -r '["ALERTMANAGER","RECEIVERS","SILENCED","INHIBITED"], (.[] |
        [.labels.alertname,([.receivers[].name]|join(",")),(.status.silencedBy|length),(.status.inhibitedBy|length)]) | @tsv'
    ;;
  monitoring-status)
    lab_kubectl -n argocd get application monitoring -o json |
      jq '{sync:.status.sync.status,health:.status.health.status,revisions:.status.sync.revisions,conditions:.status.conditions}'
    mon get deploy,sts,ds,pods,pvc,ingress
    printf 'https://%s.localhost:8443/\n' prometheus grafana alertmanager
    ;;
  monitoring-targets)
    nodes=$(lab_kubectl get nodes -o json | jq '.items | length')
    logging=false
    if logging_enabled; then logging=true; fi
    tracing=false
    registered=$(lab_kubectl -n argocd get application tempo --ignore-not-found -o name)
    if [[ -n $registered ]]; then tracing=true; fi
    sealed=false
    registered=$(lab_kubectl -n argocd get application sealed-secrets --ignore-not-found -o name)
    if [[ -n $registered ]]; then sealed=true; fi
    security=false
    registered=$(lab_kubectl -n argocd get application security-events --ignore-not-found -o name)
    if [[ -n $registered ]]; then security=true; fi
    api prometheus '/api/v1/targets?state=active' | check_target_coverage "$nodes" "$logging" "$tracing" "$sealed" "$security"
    api prometheus /api/v1/alertmanagers | jq -er '.data.activeAlertmanagers | select(length>0) | "Alertmanager discovered"'
    api alertmanager /-/ready
    printf '\n'
    grafana_health prometheus
    if $logging; then grafana_health loki; fi
    if $tracing; then
      grafana_health tempo
    else
      warn "Tempo Application not registered. Trace collection and the Grafana Tempo connection remain unverified."
    fi
    ;;
  monitoring-resources)
    for ns in monitoring logging; do
      [[ -n $(lab_kubectl get namespace "$ns" --ignore-not-found -o name) ]] || continue
      lab_kubectl -n "$ns" top pods --containers
      lab_kubectl -n "$ns" get pvc
      # local-path uses a directory on the selected K3d node. Resolve the PV
      # and node from each bound claim rather than guessing the host path.
      lab_kubectl -n "$ns" get pvc -o json | jq -r '.items[] | select(.status.phase=="Bound") | .spec.volumeName' |
        while read -r pv; do
          volume=$(lab_kubectl get pv "$pv" -o json)
          node=$(jq -er '.spec.nodeAffinity.required.nodeSelectorTerms[].matchExpressions[] |
          select(.key=="kubernetes.io/hostname") | .values[0]' <<<"$volume")
          dir=$(jq -er '.spec.local.path // .spec.hostPath.path' <<<"$volume")
          [[ $node =~ ^k3d-project2027-(agent|server)-[0-9]+$ && $dir == /*/"$pv"_"${ns}"_* ]] ||
            die "Review unexpected storage location for $pv."
          docker --context "$DOCKER_NAME" exec "$node" du -sh "$dir"
        done
    done
    colima ssh --profile "$LAB" -- sh -c 'free -m; df -h /var/lib/docker'
    ;;
  monitoring-diagnose)
    if [[ -n $(lab_kubectl get ns logging --ignore-not-found -o name) ]]; then
      lab_kubectl -n logging get svc,endpointslices,networkpolicy,pvc
      lab_kubectl -n logging get events --sort-by=.lastTimestamp | tail -20
    fi
    mon get prometheus,alertmanager,servicemonitor,podmonitor,svc,endpointslices
    mon get events --sort-by=.lastTimestamp | tail -25
    # Cross-namespace symptoms without dumping pod configuration or log contents.
    lab_kubectl get events -A --field-selector type=Warning -o json |
      jq -r '["LAST SEEN","NAMESPACE","OBJECT","REASON","COUNT"],
        (.items | sort_by(.series.lastObservedTime // .lastTimestamp // .eventTime // .metadata.creationTimestamp) |
          .[-25:][] | [.series.lastObservedTime // .lastTimestamp // .eventTime // .metadata.creationTimestamp,
            .metadata.namespace,.involvedObject.name,.reason,(.series.count // .count // 1)]) | @tsv'
    lab_kubectl get pods -A -o json |
      jq -r '["NAMESPACE","POD","PHASE","CONTAINER","RESTARTS","CURRENT","LAST EXIT","FINISHED"],
        (.items[] | select(.status.phase!="Succeeded") | . as $pod |
          ((.status.initContainerStatuses // []) + (.status.containerStatuses // []) | if length==0 then [{}] else . end)[] |
          select(.restartCount>0 or .state.waiting or $pod.status.phase!="Running" or
            (.ready!=true and .state.terminated.reason!="Completed")) |
          [$pod.metadata.namespace,$pod.metadata.name,$pod.status.phase,.name,.restartCount,
            (.state.waiting.reason // .state.terminated.reason // $pod.status.reason // .state.running.startedAt),
            .lastState.terminated.reason,.lastState.terminated.finishedAt]) | @tsv'
    lab_kubectl -n argocd get application monitoring -o json | jq '.status | {conditions,resources:[.resources[]?|select(.status!="Synced")]}'
    ;;
  monitoring-forward)
    case "${APP:-}" in
      prometheus)
        service=lab-prometheus
        ports=19090:9090
        ;;
      alertmanager)
        service=lab-alertmanager
        ports=19093:9093
        ;;
      grafana)
        service=monitoring-grafana
        ports=13000:80
        ;;
      *) die "Set APP to prometheus, alertmanager or grafana." ;;
    esac
    exec kubectl --kubeconfig="$CONFIG" --context="$KUBE_CONTEXT" -n monitoring \
      port-forward --address 127.0.0.1 "svc/$service" "$ports"
    ;;
  *) die "Unknown action. Run make help-all." ;;
esac
