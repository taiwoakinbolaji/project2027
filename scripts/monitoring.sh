#!/bin/bash
set -euo pipefail
umask 077
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
private="$HOME/.config/project2027/monitoring"

# Printing the pinned CRDs is offline with respect to Kubernetes. The caller
# explicitly reviews and applies them separately from the chart resources.
if [[ $1 == monitoring-crds ]]; then
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  fetch_monitoring_chart "$work/stack.tgz"
  helm show crds "$work/stack.tgz"
  exit
fi

CONFIG="$HOME/.kube/$LAB.yaml"
export KUBECONFIG="$CONFIG"
make status >/dev/null
mon() { lab_kubectl -n monitoring "$@"; }

certificate() {
  openssl req -x509 -newkey rsa:3072 -nodes -days 365 -sha256 \
    -subj "/CN=$2" -addext "subjectAltName=$3" -addext basicConstraints=critical,CA:FALSE \
    -addext extendedKeyUsage=serverAuth -keyout "$private/$1.key" -out "$private/$1.crt"
}

# No password in Git, shell arguments or command output. Create once. A
# partial failure can be resumed with the same complete local directory.
prepare_secrets() {
  require_tools htpasswd openssl
  [[ ! -L "$private" ]] || die "Refusing symlinked monitoring credentials."
  if [[ ! -e "$private" ]]; then
    for name in monitoring-tls node-metrics-tls metrics-auth grafana-admin; do
      [[ -z $(mon get secret "$name" --ignore-not-found -o name) ]] ||
        die "Existing Secret detected. Recover the original local files before proceeding."
    done
    mkdir -p "$private"
    certificate monitoring prometheus.localhost DNS:prometheus.localhost,DNS:alertmanager.localhost,DNS:grafana.localhost
    certificate node node-metrics.monitoring.svc DNS:node-metrics.monitoring.svc
    openssl rand -hex 24 | tr -d '\n' >"$private/metrics"
    openssl rand -hex 24 | tr -d '\n' >"$private/grafana"
    openssl rand -hex 32 | tr -d '\n' >"$private/secret-key"
    htpasswd -niB -C 10 observer <"$private/metrics" >"$private/users"
    for app in prometheus alertmanager grafana; do
      user=observer
      file=metrics
      if [[ $app == grafana ]]; then
        user="admin"
        file=grafana
      fi
      printf 'machine %s.localhost login %s password %s\n' "$app" "$user" "$(<"$private/$file")"
    done >"$private/netrc"
  fi
  for file in monitoring.{key,crt} node.{key,crt} metrics grafana secret-key users netrc; do
    [[ -s "$private/$file" && ! -L "$private/$file" ]] || die "Missing private input: $file. Recover before continuing."
  done
  create_if_missing monitoring-tls tls --cert="$private/monitoring.crt" --key="$private/monitoring.key"
  create_if_missing node-metrics-tls tls --cert="$private/node.crt" --key="$private/node.key"
  create_if_missing metrics-auth generic --from-file=users="$private/users"
  create_if_missing grafana-admin generic --from-literal=admin-user=admin \
    --from-file=admin-password="$private/grafana" --from-file=secret-key="$private/secret-key"
  # Stage the next revision without changing the active configuration.
  # No notification credentials belong in this Git-sourced policy.
  local policy
  policy=$(alert_policy_name)
  if [[ -z $(mon get secret "$policy" --ignore-not-found -o name) ]]; then
    mon create secret generic "$policy" --from-file="alertmanager.yaml=$ALERT_POLICY" --dry-run=client -o json |
      jq '.immutable=true' | mon create -f -
  fi
  mon get secret "$policy" -o json |
    jq -e --rawfile expected "$ALERT_POLICY" '.immutable and .data=={"alertmanager.yaml":($expected|@base64)}' >/dev/null ||
    die "Unexpected routing Secret. Stop and investigate before merge."
  log "Verified $policy. Argo CD selects the active revision."
}

create_if_missing() {
  local name=$1 kind=$2
  shift 2
  if [[ -z $(mon get secret "$name" --ignore-not-found -o name </dev/null) ]]; then
    mon create secret "$kind" "$name" "$@"
  else
    log "Retained existing Secret $name."
  fi
}

api() {
  curl --noproxy '*' --netrc-file "$private/netrc" --cacert "$private/monitoring.crt" \
    --max-time 15 -fsS "https://$1.localhost:8443$2"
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
  monitoring-init) prepare_secrets ;;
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
    # A completely missing job never appears as DOWN. Check expected
    # coverage and distinguish kubelet /metrics from /metrics/cadvisor.
    nodes=$(lab_kubectl get nodes -o json | jq '.items | length')
    api prometheus '/api/v1/targets?state=active' |
      jq -er --argjson nodes "$nodes" '
        .data.activeTargets |
        (sort_by(.labels.job)[] | [.labels.job,.scrapeUrl,.health,.lastError] | @tsv),
        (group_by(.labels.job) | map({key:.[0].labels.job,value:length}) | from_entries) as $jobs |
        if ($jobs | contains({"apiserver":1,"kube-state-metrics":1,"node-exporter":$nodes,
          "kubelet":($nodes*2),"lab-prometheus":2,"lab-alertmanager":2,"lab-operator":1,
          "monitoring-grafana":1,"monitoring/argocd":3,"monitoring/traefik":1}) | not)
        then error("Check missing jobs or replica counts: \($jobs)")
        elif (unique_by(.scrapeUrl)|length)!=length then error("Duplicate scrape URLs")
        elif all(.[]; .health=="up") then "\(length) targets up"
        else error("Wait for first scrapes or investigate down targets") end'
    api prometheus /api/v1/alertmanagers | jq -e '.data.activeAlertmanagers | select(length>0)'
    api alertmanager /-/ready
    printf '\n'
    api grafana /api/datasources/uid/prometheus/health | jq -e 'select(.status=="OK")'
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
