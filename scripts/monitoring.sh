#!/bin/bash
set -euo pipefail
umask 077
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
private="$HOME/.config/project2027/monitoring"
trust="$HOME/.config/project2027/project2027-ca.crt"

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

# One format for first installation and recovery. This file is private to the lab.
write_netrc() {
  local app
  for app in prometheus alertmanager; do
    printf 'machine %s.localhost login observer password %s\n' "$app" "$(<"$private/metrics")"
  done
  printf 'machine grafana.localhost login admin password %s\n' "$(<"$1")"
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
    write_netrc "$private/grafana" >"$private/netrc"
  fi
  for file in monitoring.{key,crt} node.{key,crt} metrics grafana secret-key users netrc; do
    [[ -s "$private/$file" && ! -L "$private/$file" ]] || die "Missing private input: $file. Recover before continuing."
  done
  create_if_missing monitoring-tls tls --cert="$private/monitoring.crt" --key="$private/monitoring.key"
  create_if_missing node-metrics-tls tls --cert="$private/node.crt" --key="$private/node.key"
  # Seed only a missing object. Never overwrite or silently adopt existing
  # credentials. The controller has update permission only for this name.
  if [[ -z $(mon get secret metrics-auth --ignore-not-found -o name) ]]; then
    mon create secret generic metrics-auth --from-file=users="$private/users" --dry-run=client -o json |
      jq '.metadata.annotations={"sealedsecrets.bitnami.com/managed":"true",
        "sealedsecrets.bitnami.com/skip-set-owner-references":"true"}' |
      mon create -f - -o name
  fi
  check_metrics_users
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

# Compare in memory without decoding values or printing fingerprints.
check_metrics_users() {
  # Initial setup can encounter a legacy verifier before its approved adoption.
  mon get secret metrics-auth -o json |
    jq -e --arg mode "${1:-bootstrap}" --rawfile users "$private/users" '
      .type=="Opaque" and .data=={users:($users|@base64)} and
      (.metadata.ownerReferences|length)==0 and ($mode=="bootstrap" or
        (.metadata.annotations["sealedsecrets.bitnami.com/managed"]=="true" and
         .metadata.annotations["sealedsecrets.bitnami.com/skip-set-owner-references"]=="true"))' >/dev/null ||
    die "Check metrics-auth against the protected local users file. Do not overwrite it."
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
  curl -q --noproxy '*' --netrc-file "${3:-$private/netrc}" --cacert "$trust" \
    --max-time 15 -fsS "https://$1.localhost:8443$2"
}

# Patch one key only. Never put a password in argv or a last-applied annotation.
patch_grafana_password() {
  jq -n --rawfile password "$1" '{data:{"admin-password":($password|@base64)}}' |
    mon patch secret grafana-admin --type=merge --patch-file=/dev/stdin --dry-run="$2" -o name 2>/dev/null ||
    die "Grafana Secret patch failed (dry-run=$2). Check RBAC and preserve the staged credentials."
}

reset_grafana() {
  set +x
  local next="$private/.grafana-reset" file
  [[ ${CONFIRM:-} == "$LAB" ]] || die "Read docs/runbooks/monitoring.md#recover-grafana-access before confirming a password reset."
  [[ -d $private && -O $private && ! -L $private ]] || die "Check the private directory."
  for file in grafana metrics netrc secret-key monitoring.crt; do
    [[ -s $private/$file && -O $private/$file && ! -L $private/$file ]] || die "Recover the original private $file first."
  done
  mon get secret grafana-admin -o json |
    jq -e --rawfile key "$private/secret-key" '
      .data["admin-user"]==("admin"|@base64) and .data["secret-key"]==($key|@base64)
    ' >/dev/null || die "Unexpected Grafana user or encryption key. Check the original backup."
  mon get deployment monitoring-grafana -o json |
    jq -e '.status.readyReplicas==1 and any(.spec.template.spec.volumes[];
      .persistentVolumeClaim.claimName=="grafana-data")' >/dev/null || die "Check Grafana readiness and storage."
  api grafana /api/health | jq -e '.database=="ok"' >/dev/null || die "Check the Grafana database."

  # Keep the staged files if interrupted. A retry must use the same password
  # until SQLite, the Secret and both local clients agree.
  if [[ ! -e $next && ! -L $next ]]; then
    write_netrc "$private/grafana" | cmp -s - "$private/netrc" ||
      die "Unexpected netrc contents. Preserve custom entries and reconcile the lab files first."
    mkdir -m 700 "$next"
    openssl rand -hex 24 | tr -d '\n' >"$next/grafana"
  fi
  [[ -d $next && -O $next && ! -L $next && -f $next/grafana && ! -L $next/grafana && ! -L $next/netrc ]] ||
    die "Inspect the interrupted private reset."
  if [[ $(wc -c <"$next/grafana") -ne 48 ]] || ! grep -Eq '^[0-9a-f]{48}$' "$next/grafana"; then
    die "Incomplete staged password. Stop and inspect the private reset."
  fi
  write_netrc "$next/grafana" >"$next/netrc"
  patch_grafana_password "$next/grafana" server
  mon exec -i deployment/monitoring-grafana -c grafana --request-timeout=60s -- \
    /usr/share/grafana/bin/grafana cli --homepath /usr/share/grafana --config /etc/grafana/grafana.ini \
    admin reset-admin-password --password-from-stdin <"$next/grafana" >/dev/null 2>&1 ||
    die "Grafana CLI reset failed. Check the pod, database and CLI before retrying."
  api grafana /api/user "$next/netrc" | jq -e '.login=="admin" and .isGrafanaAdmin==true' >/dev/null ||
    die "New login not verified. Preserve the staged files and check the runbook."
  patch_grafana_password "$next/grafana" none
  mv "$next/netrc" "$private/netrc"
  mv "$next/grafana" "$private/grafana"
  rmdir "$next"
  log "Verified Grafana admin login and updated the private credentials."
}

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

# A matching Secret alone does not prove that a login works. Check local
# files, cluster contents and the actual consumers without showing values.
check_tls_pair() {
  local namespace=$1 name=$2 stem=$3 host=$4
  lab_kubectl -n "$namespace" get secret "$name" -o json |
    jq -e --rawfile cert "$stem.crt" --rawfile key "$stem.key" '
      .type=="kubernetes.io/tls" and .data=={"tls.crt":($cert|@base64),"tls.key":($key|@base64)}' >/dev/null ||
    die "Check $namespace/$name against the original operator backup."
  openssl x509 -in "$stem.crt" -pubkey -noout |
    cmp -s - <(openssl pkey -in "$stem.key" -passin pass: -pubout) ||
    die "Mismatched key pair for $namespace/$name."
  openssl verify -trusted "$stem.crt" -verify_hostname "$host" -purpose sslserver "$stem.crt" >/dev/null ||
    die "Check the hostname and validity of $namespace/$name."
  openssl x509 -in "$stem.crt" -noout -checkend 2592000 >/dev/null ||
    die "Renew $namespace/$name within 30 days."
  log "$namespace/$name matches, valid for more than 30 days."
}

check_credentials() {
  set +x
  require_tools openssl cmp curl ruby
  local argo="$HOME/.config/project2027/argocd/argocd.localhost" host code nodes
  ruby -e '
    ARGV.each do |path|
      st = File.lstat(path)
      abort "Check ownership or permissions of #{path}" unless st.owned? &&
        (st.mode & 0077).zero? && (st.directory? || (st.file? && st.size > 0))
    end
  ' "$private" "${argo%/*}" "$private"/{monitoring.crt,monitoring.key,node.crt,node.key,grafana,secret-key,metrics,users,netrc} "$argo".{crt,key}
  check_tls_pair monitoring monitoring-tls "$private/monitoring" prometheus.localhost
  check_tls_pair monitoring node-metrics-tls "$private/node" node-metrics.monitoring.svc
  make certificate-status
  write_netrc "$private/grafana" | cmp -s - "$private/netrc" ||
    die "Client files differ. Inspect the recovery procedure before resetting any login."
  mon get secret grafana-admin -o json |
    jq -e --rawfile pw "$private/grafana" --rawfile key "$private/secret-key" '
      .type=="Opaque" and .data=={"admin-user":("admin"|@base64),
        "admin-password":($pw|@base64),"secret-key":($key|@base64)}' >/dev/null ||
    die "Grafana bootstrap inputs differ. Preserve the encryption key and check the protected backup."
  api grafana /api/user | jq -e '.login=="admin" and .isGrafanaAdmin==true' >/dev/null ||
    die "Grafana rejected the saved admin login. See the monitoring recovery runbook."
  log "Grafana bootstrap files and active admin login verified."
  for host in prometheus alertmanager; do
    code=$(curl -q --noproxy '*' --max-time 15 --cacert "$trust" -sS -o /dev/null \
      -w '%{http_code}' "https://$host.localhost:8443/-/ready")
    [[ $code == 401 ]] || die "Expected a login challenge from $host, received HTTP $code."
    code=$(curl -q --noproxy '*' --max-time 15 --cacert "$trust" --netrc-file "$private/netrc" \
      -sS -o /dev/null -w '%{http_code}' "https://$host.localhost:8443/-/ready")
    [[ $code == 200 ]] || die "Check $host readiness and metrics authentication (HTTP $code)."
  done
  nodes=$(lab_kubectl get nodes -o json | jq '.items|length')
  api prometheus '/api/v1/targets?state=active' |
    jq -e --argjson n "$nodes" '[.data.activeTargets[] | select(.labels.job=="node-exporter")] |
      length==$n and $n>0 and all(.[]; .health=="up" and (.scrapeUrl|startswith("https://")))' >/dev/null ||
    die "Check node-exporter TLS scrapes with make monitoring-targets."
  log "Metrics login challenges, authenticated access and HTTPS node scrapes verified."
  code=$(curl -q --noproxy '*' --max-time 15 --cacert "$trust" -sS -o /dev/null \
    -w '%{http_code}' https://argocd.localhost:8443/api/v1/applications)
  [[ $code == 401 ]] || die "Expected Argo CD to reject anonymous API access, received HTTP $code."
  log "Argo CD TLS and anonymous access rejection verified."
  # An authenticated Kubernetes API is required for validation. No keys
  # or live Secret data are passed to the repository validators.
  require_tools kubeseal
  kubeseal --kubeconfig="$CONFIG" --context="$KUBE_CONTEXT" --controller-name=sealed-secrets \
    --controller-namespace=sealed-secrets --validate <observability/prometheus/resources/metrics-auth.yaml ||
    die "Check the controller proxy, strict identity and retained sealing keys."
  log "Controller can decrypt the checked-out metrics-auth ciphertext."

  local initial
  initial=$(lab_kubectl -n argocd get secret argocd-initial-admin-secret --ignore-not-found -o name)
  if [[ -n $initial ]]; then
    warn "Argo CD initial admin Secret still exists. Review docs/runbooks/argocd.md#sign-in."
  fi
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

security_count() {
  local q
  q=$(jq -nr --arg expr "sum(count_over_time($1 [${2:-2m}])) or vector(0)" '$expr|@uri')
  api grafana "/api/datasources/proxy/uid/loki/loki/api/v1/query?query=$q" |
    jq -er 'select(.status=="success") | .data.result[0].value[1] | tonumber'
}

case "$1" in
  security-status)
    make audit-status
    lab_kubectl -n argocd get application security-events -o json |
      jq -e '.spec.project=="logging" and .spec.source.path=="observability/security" and
        .spec.destination.namespace=="logging" and .spec.syncPolicy.automated==null and
        .status.sync.status=="Synced" and .status.health.status=="Healthy"' >/dev/null ||
      die "Review manual security-events ownership and sync health."
    # The API mirrors serviceAccountName in the deprecated serviceAccount field.
    # Remove only an identical alias before reusing the offline Pod and RBAC checks.
    lab_kubectl -n logging get ds/falco-pilot ds/audit-reader sa/falco-pilot sa/audit-reader -o json |
      jq -e '.items | select(length==4 and all(.[]; if .kind=="ServiceAccount" then
        .automountServiceAccountToken==false else
        .status.observedGeneration==.metadata.generation and .status.desiredNumberScheduled==1 and
        .status.updatedNumberScheduled==1 and .status.numberReady==1 and (.status.numberMisscheduled//0)==0 end))
        | map(if .kind=="DaemonSet" then .spec.template.spec |=
          (if .serviceAccount==.serviceAccountName then del(.serviceAccount) else . end) else . end)' |
      ruby scripts/check-rbac.rb security-events || die "Check pilot rollout, placement, accounts and host access."
    api prometheus '/api/v1/targets?state=active' | jq -e '
      [.data.activeTargets[]|select(.labels.job=="monitoring/security-events")]
      | (map(.labels.sensor)|sort)==["audit-reader","falco-pilot"] and all(.[];.health=="up")' >/dev/null ||
      die "Check the two security scrapes."
    api grafana /api/dashboards/uid/project2027-security |
      jq -e --slurpfile expected observability/grafana/dashboards/security.json '
        def queries: [.panels[]|[.id,.datasource.uid,.targets[].expr]] | sort;
        (.dashboard|queries)==($expected[0]|queries)' >/dev/null || die "Review security dashboard queries."
    audit=$(security_count '{cluster="project2027",source="k8s_audit"}')
    heartbeats=$(security_count '{cluster="project2027",source="falco"} |= "Falco internal: metrics snapshot"')
    log "Last two minutes: $audit audit records, $heartbeats Falco heartbeats."
    ((audit > 0 && heartbeats > 0)) || die "Check security pipeline freshness."
    api grafana /api/datasources/proxy/uid/loki/prometheus/api/v1/rules |
      jq -e '[.data.groups[]|select(.name=="project2027.events")|.rules[]|select(.health=="ok")|.name]
        | sort==["AuditStreamMissing","ClusterAuthorizationChanged","CriticalRuntimeDetection",
          "RepeatedAPIForbidden","RuntimeStreamMissing"]' >/dev/null || die "Check Loki security rule evaluation."
    api prometheus /api/v1/rules |
      jq -e '[.data.groups[]|select(.name=="project2027.security")|.rules[]|select(.health=="ok")|.name]
        | sort==["FalcoPilotUnavailable","SecurityEventCollectionFailure"]' >/dev/null ||
      die "Check Prometheus security rule evaluation."
    log "Security rules evaluated successfully. Check active alerts and delivery separately."
    make monitoring-alerts
    ;;
  security-test)
    [[ ${CONFIRM:-} == project2027 ]] || die "Approval and CONFIRM=project2027 required."
    pod=$(lab_kubectl -n platform-lab get pods -l app.kubernetes.io/name=nginx \
      --field-selector=spec.nodeName=k3d-project2027-agent-0,status.phase=Running -o json |
      jq -er 'select(.items|length==1)|.items[0].metadata.name')
    [[ $pod == nginx-* ]] || die "No unique Nginx target on the pilot."
    expr="{cluster=\"project2027\",source=\"falco\"} |= \"Project Nginx identity utility\" |= \"scope=platform-lab\" |= \"workload=$pod\""
    [[ $(security_count "$expr") == 0 ]] || die "Wait for the last test to leave the two-minute window."
    # Readiness probes also use exec. Exclude their earlier audit activity.
    start=$SECONDS
    lab_kubectl -n platform-lab exec "$pod" -c nginx -- id >/dev/null
    for ((i = 0; i < 18; i++)); do
      sleep 5
      count=$(security_count "$expr")
      if ((count > 0)); then
        [[ $count == 1 ]] || die "Duplicate detection. Review sensor placement."
        audit=$(security_count '{cluster="project2027",source="k8s_audit"} |= "sub=exec " |= "scope=platform-lab " |= "code=101 "' "$((SECONDS - start + 1))s")
        ((audit > 0)) || continue
        log "One attributed detection and matching namespace exec activity."
        exit
      fi
    done
    die "Missing detection or fresh exec audit activity. Check collection lag, metadata and shared-kernel visibility."
    ;;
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
      die "Inspect GitOps registration and revisions. See docs/runbooks/monitoring.md#install-tracing."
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
  monitoring-init) prepare_secrets ;;
  monitoring-reset-grafana) reset_grafana ;;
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
  sealed-secrets-status | credentials-status)
    lab_kubectl -n argocd get application sealed-secrets -o json |
      jq -e '.status | {sync:.sync.status,health:.health.status} | select(.sync=="Synced" and .health=="Healthy")' ||
      die "Check the sealed-secrets Application sync and health."
    lab_kubectl -n sealed-secrets rollout status deployment/sealed-secrets --timeout=5s
    # Never display controller errors, ciphertext or data from the generated Secret.
    credential=$(mon get sealedsecrets.bitnami.com metrics-auth --ignore-not-found -o json)
    if [[ -z $credential ]]; then
      [[ $1 == sealed-secrets-status ]] || die "The metrics-auth SealedSecret is missing."
      log "Controller ready. metrics-auth has not been onboarded."
    else
      jq -e '.status.observedGeneration==.metadata.generation and
        any(.status.conditions[]?;.type=="Synced" and .status=="True")' <<<"$credential" >/dev/null ||
        die "Check metrics-auth reconciliation."
      check_metrics_users managed
      log "metrics-auth reconciled, protected from cascading deletion and matches local users."
    fi
    if [[ $1 == credentials-status ]]; then check_credentials; fi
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
