#!/bin/bash
# Create, verify and recover the lab's private monitoring credentials.
set -euo pipefail
umask 077

# shellcheck source=scripts/live.sh
source "$(dirname "${BASH_SOURCE[0]}")/live.sh"

make status >/dev/null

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

case "$1" in
  monitoring-init) prepare_secrets ;;
  monitoring-reset-grafana) reset_grafana ;;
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
  *) die "Unknown credential action. Run make help-all." ;;
esac
