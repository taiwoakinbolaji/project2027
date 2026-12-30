#!/bin/bash

inspect_cluster() {
  local summary
  # Reduce the inventory immediately. Full K3d JSON includes private node environment.
  summary=$(lab_k3d cluster list -o json | jq -er --arg name "$LAB" '
    if type!="array" then error("invalid inventory") else . end |
    map(select(.name==$name)) |
    if length==0 then "missing 0 0"
    elif length!=1 then error("ambiguous inventory")
    else .[0] |
      (if .serversRunning==0 and .agentsRunning==0 and
          ([.nodes[] | select(.State.Running)] | length)==0 then "stopped"
       elif .serversRunning==.serversCount and .agentsRunning==.agentsCount and
          .hasLoadbalancer and any(.nodes[]; .role=="loadbalancer" and .State.Running) then "running"
       else "partial" end) as $state |
      "\($state) \(.serversCount) \(.agentsCount)"
    end') || die "Cannot determine K3d inventory. No lifecycle action taken."
  read -r CLUSTER_STATE FOUND_SERVERS FOUND_AGENTS <<<"$summary"
  log "K3d $LAB: $CLUSTER_STATE (servers=$FOUND_SERVERS agents=$FOUND_AGENTS)"
}

check_topology() {
  if [[ "$FOUND_SERVERS" != "$SERVERS" || "$FOUND_AGENTS" != "$AGENTS" ]]; then
    warn "Cluster drift: expected $SERVERS server(s) and $AGENTS agent(s). Review inventory. Automatic replacement is disabled."
    return 1
  fi
}

# A working URL can belong to another VM. Check the owner before using it.
check_binding() {
  local published
  published=$(docker port "k3d-$LAB-serverlb" | LC_ALL=C sort) || die "Cannot inspect the K3d load balancer."
  [[ "$published" == "$BINDINGS" ]] || die "Unexpected API or ingress bindings on $DOCKER_NAME. Compare docker port output with $CLUSTER_YAML."
}

check_host_ports() {
  local port listeners rc
  local IFS=,
  for port in $PORTS; do
    if listeners=$(lsof -nP -iTCP:"$port" -sTCP:LISTEN); then
      die "TCP $port is in use on the Mac. Check other Docker contexts, including colima, before creating or resuming a cluster."
    else
      rc=$?
      [[ $rc == 1 && -z "$listeners" ]] || die "Cannot check TCP $port with lsof."
    fi
  done
}

check_ports() {
  local port guest
  local IFS=,
  # A port can be free on the Mac but already in use inside the Colima VM.
  check_host_ports
  guest=$(colima ssh --profile "$LAB" -- ss -H -lnt) || die "Cannot inspect VM listeners."
  for port in $PORTS; do
    if awk '{print $4}' <<<"$guest" | grep -E ":$port$" >/dev/null; then
      die "TCP $port is in use inside $LAB. Inspect Docker port mappings."
    fi
  done
  log "Ports $PORTS: no conflicting listeners"
}

check_creation() {
  local objects names
  # A missing K3d inventory entry can still leave Docker volumes or client
  # credentials behind. Reusing the name could hide a recovery problem.
  check_ports
  objects=$(docker ps -a --filter "name=k3d-$LAB-" --format '{{.Names}}')
  [[ -z "$objects" ]] || die "Existing lab containers found. Check the dedicated Docker inventory."
  objects=$(docker network ls --filter "name=^k3d-$LAB$" --format '{{.Name}}')
  [[ -z "$objects" ]] || die "A matching Docker network exists. Investigate before creation."
  objects=$(docker volume ls --filter "name=k3d-$LAB-" --format '{{.Name}}')
  [[ -z "$objects" ]] || die "A matching Docker volume exists. Review its ownership and data."
  if [[ -f "$CONFIG" ]]; then
    names=$(lab_kubectl config get-contexts -o name)
    if grep -Fxq "$KUBE_CONTEXT" <<<"$names"; then
      die "$KUBE_CONTEXT already exists but this engine has no cluster. Verify ownership before using a fresh isolated KUBECONFIG."
    fi
  fi
}

ensure_cluster() {
  # "up" and "cluster-create" may provision a missing cluster. "cluster-start"
  # is for resuming one whose existing state and data the operator expects.
  case "$CLUSTER_STATE" in
    missing)
      [[ "$1" != cluster-start ]] || die "Cluster missing on $DOCKER_NAME. Check ownership before make cluster-create."
      check_creation
      lab_k3d cluster create --config "$CLUSTER_YAML"
      ;;
    stopped)
      check_topology
      check_ports
      lab_k3d cluster start "$LAB" --wait --timeout "$TIMEOUT"
      ;;
    running)
      log "Cluster already running. Verifying without restarting."
      ;;
    partial) die "Partial cluster. Inspect docker --context $DOCKER_NAME ps -a and logs before recovery." ;;
  esac
  inspect_cluster
  [[ "$CLUSTER_STATE" == running ]] || die "K3d did not report a running cluster."
  check_topology
  register_context
  # Running node containers can precede API readiness and add-on startup.
  wait_for_health
}

stop_cluster() {
  case "$CLUSTER_STATE" in
    missing | stopped)
      log "Nothing to stop on $DOCKER_NAME."; return 0
      ;;
  esac
  lab_k3d cluster stop "$LAB"
  inspect_cluster
  [[ "$CLUSTER_STATE" == stopped ]] || die "Cluster stop not confirmed. Leaving the VM running."
}

delete_cluster() {
  local answer
  if [[ "$CLUSTER_STATE" == missing ]]; then
    log "No dedicated cluster to delete."
    return 0
  fi
  warn "Permanent data loss on $DOCKER_NAME: cluster state, Secrets and local volumes. Verify backups first."
  printf 'Type DELETE %s AND LOSE DATA to confirm: ' "$LAB" >&2
  IFS= read -r answer && [[ "$answer" == "DELETE $LAB AND LOSE DATA" ]] ||
    die "Deletion cancelled."
  # K3d also looks for a standalone file under HOME during deletion.
  HOME="$WORK" lab_k3d cluster delete "$LAB"
  inspect_cluster
  [[ "$CLUSTER_STATE" == missing ]] || die "Deletion incomplete. Inspect Docker resources."
  log "Cluster removed. User kubeconfigs were preserved. Retire stale entries before rebuilding."
}
