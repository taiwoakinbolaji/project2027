#!/bin/bash
# Print the address of every service the running lab publishes. Names come from
# the live cluster and ports from the K3d configuration, so a new Ingress shows
# up without editing this file. Read only. Passwords are never printed.
set -euo pipefail

# shellcheck source=scripts/live.sh
source "$(dirname "${BASH_SOURCE[0]}")/live.sh"
require_tools kubectl jq ruby curl

make status >/dev/null || die "The lab is not ready. Run make up, then make urls again."
read_settings

# Traefik listens on 80 and 443. K3d publishes them on different Mac ports.
mac_port() { sed -n "s|^$1/tcp -> 127\.0\.0\.1:||p" <<<"$BINDINGS"; }
http_port=$(mac_port 80)
https_port=$(mac_port 443)
[[ -n "$http_port" && -n "$https_port" ]] || die "Cannot find the ingress ports in $CLUSTER_YAML."

# Print "scheme host" lines. Most services use an Ingress. Argo CD handles its
# own TLS, so it uses a Traefik TCP route instead.
published_hosts() {
  lab_kubectl get ingress -A -o json | jq -r '.items[] |
    [.spec.tls[]?.hosts[]?] as $tls | .spec.rules[]?.host // empty |
    (if IN($tls[]) then "https " else "http " end) + .' || return 1
  lab_kubectl get ingressroutetcps.traefik.io -A -o json | jq -r '.items[].spec.routes[].match |
    capture("HostSNI\\(`(?<host>[^`*]+)`\\)") | "https " + .host'
}

login_name() {
  case "$1" in
    argocd | grafana) echo admin ;;
    prometheus | alertmanager) echo observer ;;
    *) echo - ;;
  esac
}

# Ask the service itself. A login page or challenge means that it is working.
check_url() {
  local url=$1 host=$2 port=$3 code rc=0
  code=$(curl -q --noproxy '*' --resolve "$host:$port:127.0.0.1" --cacert "$trust" \
    --max-time 5 -s -o /dev/null -w '%{http_code}' "$url") || rc=$?
  case "$rc:$code" in
    0:2?? | 0:3?? | 0:401) echo ready ;;
    0:*) echo "not ready (HTTP $code)" ;;
    60:* | 77:*) echo "certificate problem, run make verify-https" ;;
    *) echo "no answer" ;;
  esac
}

row() { printf '  %-14s%-42s%-10s%s\n' "$@"; }

hosts=$(published_hosts | sort -k2 | uniq)
browser="" terminal="" waiting=false
while read -r scheme host; do
  [[ -n "$host" ]] || continue
  name=${host%%.*}
  port=$http_port
  if [[ "$scheme" == https ]]; then port=$https_port; fi
  url="$scheme://$host:$port"
  state=$(check_url "$url" "$host" "$port")
  if [[ "$state" != ready ]]; then waiting=true; fi
  line=$(row "$name" "$url" "$(login_name "$name")" "$state")
  # macOS resolves only .localhost names to this Mac without extra setup.
  if [[ "$host" == *.localhost ]]; then
    browser+="$line"$'\n'
  else
    terminal+="$line"$'\n'"    curl --resolve $host:$port:127.0.0.1 $url/"$'\n'
  fi
done <<<"$hosts"

if [[ -n "$browser" ]]; then
  log "Open in a browser"
  row NAME URL LOGIN STATE
  log "$browser"
fi
if [[ -n "$terminal" ]]; then
  log "Use from a terminal (this name does not open in a browser)"
  log "$terminal"
fi
if [[ -z "$browser$terminal" ]]; then
  log "No services are published yet. To install them follow docs/runbooks/shutdown-and-rebuild.md."
  log ""
fi

log "Kubernetes API"
log "  $API (use make status or the lab command)"

internal=$(lab_kubectl get services -A -o json | jq -r '.items[] |
  select((.metadata.name | IN("loki","tempo","alloy")) and .spec.clusterIP != "None") |
  [.metadata.name, "\(.metadata.name).\(.metadata.namespace).svc", ([.spec.ports[].port | tostring] | join(", "))] | @tsv')
if [[ -n "$internal" ]]; then
  log ""
  log "Inside the cluster only (view them in Grafana, Explore)"
  while IFS=$'\t' read -r name address ports; do
    printf '  %-14s%-42sports %s\n' "$name" "$address" "$ports"
  done <<<"$internal"
fi

log ""
log "Passwords: docs/runbooks/shutdown-and-rebuild.md#sign-in-after-a-rebuild"
if $waiting; then
  log "Some services are not ready. After a restart wait a few minutes and run make urls again."
fi
