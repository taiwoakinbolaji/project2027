#!/bin/bash
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
umask 077
policy=platform/audit/policy.yaml
flags=platform/audit/90-project2027.yaml
server=k3d-project2027-server-0
dir=/etc/rancher/k3s/config.yaml.d
config=$dir/90-project2027.yaml
target=/var/lib/rancher/k3s/server/project2027-audit.yaml
logs=/var/log/project2027-audit
CONFIG="$HOME/.kube/project2027.yaml"
unset DOCKER_HOST DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH DOCKER_TLS COLIMA_PROFILE COLIMA_HOME
engine() { docker --context colima-project2027 "$@"; }
node() { engine exec "$server" "$@"; }

validate() {
  ruby -ryaml - "$policy" "$flags" <<'RUBY'
p, cfg = ARGV.map { |path| YAML.safe_load(File.read(path)) }
rules = p.fetch("rules")
abort "Require body-free audit policy" unless p["apiVersion"] == "audit.k8s.io/v1" && p["kind"] == "Policy" &&
  p["omitStages"] == ["RequestReceived"] && rules.last == {"level"=>"Metadata"} &&
  rules.all? { |r| r["level"] == "Metadata" || r == {"level"=>"None","nonResourceURLs"=>%w[/healthz* /readyz* /livez* /metrics]} }
args = cfg.fetch("kube-apiserver-arg+")
abort "Unexpected API overrides" unless cfg.size == 1 && args.size == 7 && args.sort == %w[
  audit-policy-file=/var/lib/rancher/k3s/server/project2027-audit.yaml
  audit-log-path=/var/log/project2027-audit/audit.log audit-log-format=json audit-log-mode=batch
  audit-log-maxsize=20 audit-log-maxbackup=3 audit-log-maxage=3].sort
RUBY
  log "Metadata policy and bounded API log settings checked."
}

case "$1" in
  audit-validate)
    validate; exit
    ;;
  audit-enable | audit-rollback) [[ ${CONFIRM:-} == project2027 ]] || die "Approval and CONFIRM=project2027 required." ;;
  audit-status) ;;
  *) die "Unknown action." ;;
esac
[[ $(lab_kubectl config current-context) == "$KUBE_CONTEXT" ]] || die "Unexpected context."
engine inspect "$server" | jq -e '.[0] | .Config.Labels["k3d.cluster"]=="project2027" and
  .Config.Labels["k3d.role"]=="server" and .State.Running and
  ([.Mounts[]|select(.Type=="volume" and .RW)|.Destination] | contains(["/var/log","/var/lib/rancher/k3s"]))' >/dev/null ||
  die "Review server identity and volumes."
check_file() {
  node test ! -L "$1"
  node cat "$1" | cmp -s - "$2" || die "Missing or different audit configuration."
}
case "$1" in
  audit-enable)
    validate
    make status >/dev/null
    node sh -ec 'test ! -e /etc/rancher/k3s/config.yaml && test ! -e "$1" && test ! -e "$2" && test ! -e "$3" || exit 1
      umask 077; mkdir "$1" "$3"' check "$dir" "$target" "$logs"
    engine exec -i "$server" sh -ec 'umask 077; set -C; cat > "$1"' write "$target" <"$policy"
    check_file "$target" "$policy"
    engine exec -i "$server" sh -ec 'umask 077; set -C; cat > "$1.tmp"; mv "$1.tmp" "$1"' write "$config" <"$flags"
    check_file "$config" "$flags"
    ;;
  audit-rollback)
    check_file "$config" "$flags"
    node sh -ec 'test ! -e "$1.disabled"; mv "$1" "$1.disabled"' rollback "$config"
    ;;
  audit-status)
    check_file "$config" "$flags"
    check_file "$target" "$policy"
    [[ $(node stat -c '%a %u %g' "$logs") == '700 0 0' ]]
    [[ $(node stat -c '%a %u %g' "$logs/audit.log") == '600 0 0' ]]
    node tail -n 500 "$logs/audit.log" | jq -es '
      length>0 and all(.[]; .level=="Metadata" and (has("requestObject") or has("responseObject") | not))' >/dev/null
    log "Audit files match. Active log is root-only and sampled events have no bodies."
    exit
    ;;
esac
engine restart -t 60 "$server" >/dev/null
for ((i = 0; i < 60; i++)); do
  if [[ $(lab_kubectl get --raw=/readyz 2>/dev/null) == ok ]]; then
    log "API ready. Check all nodes, workloads and audit status."
    exit
  fi
  sleep 2
done
die "API not ready. Follow docs/runbooks/security-events.md."
