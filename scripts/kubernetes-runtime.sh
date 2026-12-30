#!/bin/bash

# A merged KUBECONFIG can read several files, but registration needs one
# unambiguous destination for the update and its private backup.
select_config() {
  CONFIG=${KUBECONFIG:-$HOME/.kube/$LAB.yaml}
  [[ "$CONFIG" != *:* ]] || die "Multiple KUBECONFIG paths. Select one file outside Git for this command."
  [[ "$CONFIG" == /* ]] || CONFIG="$PWD/$CONFIG"
  [[ ! -L "$CONFIG" && (! -e "$CONFIG" || -f "$CONFIG") ]] ||
    die "Use one regular kubeconfig file. Resolve links explicitly."
  local parent
  parent=$(dirname "$CONFIG")
  while [[ ! -d "$parent" ]]; do parent=$(dirname "$parent"); done
  parent=$(cd "$parent" && pwd -P)
  [[ "$parent/" != "$ROOT/"* && "$CONFIG" != *"/../"* ]] ||
    die "Choose a kubeconfig outside the checkout using an unambiguous path."
}

verify_config() {
  local url
  [[ -s "$CONFIG" ]] || {
    warn "Missing kubeconfig. Run make kubeconfig."; return 1
  }
  url=$(lab_kubectl config view --minify -o json |
    jq -er '.clusters[0].cluster | select(."insecure-skip-tls-verify" != true) | .server') ||
    {
      warn "Context $KUBE_CONTEXT unavailable or TLS verification disabled. Verify ownership before running make kubeconfig."; return 1
    }
  [[ "$url" == "$API" ]] || {
    warn "Unexpected API URL for $KUBE_CONTEXT. Expected $API. Check ownership before repair."; return 1
  }
}

# Compare complete credentials locally without printing them or passing them as arguments.
# Refuse changes to unrelated entries, including users shared by multiple contexts.
config_snapshot() {
  CONFIG="$1" lab_kubectl config view --raw -o json >"$2"
}

register_context() {
  local dir backup
  [[ "$CLUSTER_STATE" == running ]] || die "No running $LAB on $DOCKER_NAME. Verify the owning engine."
  check_binding
  dir=$(dirname "$CONFIG")
  mkdir -p "$dir"
  # Stage beside the destination so the final rename stays on one filesystem.
  # Until the merge passes every check, the original file remains in place.
  STAGE=$(mktemp "$dir/.project2027.XXXXXXXX")
  if [[ -f "$CONFIG" ]]; then
    cp "$CONFIG" "$WORK/original"
    cat "$WORK/original" >"$STAGE"
  fi
  config_snapshot "$STAGE" "$WORK/before"
  jq -e --arg ctx "$KUBE_CONTEXT" '
    (any(.contexts[]?; .name==$ctx) or
      (all(.clusters[]?; .name!=$ctx) and all(.users[]?; .name!=("admin@"+$ctx)))) and
    all(.contexts[]?;
      if .name==$ctx then .context.cluster==$ctx and .context.user==("admin@"+$ctx)
      else .context.cluster!=$ctx and .context.user!=("admin@"+$ctx) end)
  ' "$WORK/before" >/dev/null || die "Conflicting or shared lab credentials. Choose a separate KUBECONFIG."

  lab_k3d kubeconfig merge "$LAB" --output "$STAGE" --update=true --kubeconfig-switch-context=false >/dev/null
  CONFIG="$STAGE" verify_config || die "Generated kubeconfig did not match the lab. Original preserved."
  config_snapshot "$STAGE" "$WORK/after"
  # Exclude only the lab entries. Compare by name because a merge can reorder
  # the lists even when all other contexts and credentials are unchanged.
  jq -es --arg ctx "$KUBE_CONTEXT" '
    def others:
      [(.contexts // [] | map(select(.name!=$ctx)) | sort_by(.name)),
       (.clusters // [] | map(select(.name!=$ctx)) | sort_by(.name)),
       (.users // [] | map(select(.name!=("admin@"+$ctx))) | sort_by(.name))];
    (.[0] | others)==(.[1] | others) and
    ((.[0]["current-context"] // "")=="" or .[0]["current-context"]==.[1]["current-context"])
  ' "$WORK/before" "$WORK/after" >/dev/null || die "Merge would alter unrelated entries. Original preserved."
  if [[ -f "$WORK/original" ]]; then
    cmp -s "$WORK/original" "$CONFIG" || die "Kubeconfig changed concurrently. Retry after inspection."
    if jq -es 'def ordered: (. // [] | sort_by(.name));
       def sorted: .contexts |= ordered | .clusters |= ordered | .users |= ordered;
       (.[0]|sorted)==(.[1]|sorted)' "$WORK/before" "$WORK/after" >/dev/null; then
      log "Kubeconfig: $KUBE_CONTEXT already current in file (selection unchanged)"
      return 0
    fi
    backup=$(mktemp "$dir/.project2027-backup.XXXXXXXX")
    cat "$WORK/original" >"$backup"
    log "Private kubeconfig backup: $backup"
  else
    [[ ! -e "$CONFIG" && ! -L "$CONFIG" ]] || die "Destination appeared during merge. Retry."
  fi
  chmod 600 "$STAGE"
  mv "$STAGE" "$CONFIG"
  STAGE=""
  log "Registered $KUBE_CONTEXT in $CONFIG. Use this file with kubectl --kubeconfig and --context $KUBE_CONTEXT."
}

api_probe() {
  local response
  response=$(lab_kubectl get --raw="/$1") && [[ "$response" == ok ]]
}

nodes_ready() {
  local nodes
  nodes=$(lab_kubectl get nodes -o json | jq -c '
    [.items[] | {name:.metadata.name,
      ready:any(.status.conditions[]?; .type=="Ready" and .status=="True"),
      pressure:[.status.conditions[]? | select(.status=="True") | .type | select(endswith("Pressure"))]}]
  ') || return 1
  jq -r --argjson expected "$EXPECTED" '
    "Nodes: \(map(select(.ready))|length)/\(length) Ready (expected \($expected))",
    (.[] | "  \(.name) \(if .ready then "Ready" else "NotReady" end)" +
      (if .pressure==[] then "" else " " + (.pressure|join(", ")) end))
  ' <<<"$nodes" || return 1
  jq -e --argjson count "$EXPECTED" 'length==$count and all(.[]; .ready and .pressure==[])' <<<"$nodes" >/dev/null
}

# Healthy remaining pods alone cannot reveal a missing or scaled-down controller.
controllers_ready() {
  local problems
  problems=$(lab_kubectl -n kube-system get deployments,daemonsets -o json |
    jq -r --argjson count "$EXPECTED" '
      .items as $items |
      (["coredns","metrics-server","local-path-provisioner","traefik"][] as $name |
       select(any($items[]; .kind=="Deployment" and .metadata.name==$name and
         .spec.replicas>0 and .status.availableReplicas==.spec.replicas) | not) |
       "Deployment/" + $name),
      (select(any($items[]; .kind=="DaemonSet" and
        .metadata.labels["svccontroller.k3s.cattle.io/svcname"]=="traefik" and
        .status.desiredNumberScheduled==$count and .status.numberReady==$count) | not) |
       "Traefik ServiceLB DaemonSet")
    ') || return 1
  if [[ -n "$problems" ]]; then
    warn "Missing or unavailable system controllers: $problems"
    return 1
  fi
  log "System controllers: packaged deployments available, Traefik ServiceLB Ready on $EXPECTED nodes"
}

# Startup retries transient failures. "make status" calls check_health once
# so a diagnostic request returns the current failure immediately.
wait_for_health() {
  local deadline=$((SECONDS + WAIT_SECONDS))
  log "Waiting up to $TIMEOUT for $API, $EXPECTED Ready nodes, system pods and storage."
  while ((SECONDS < deadline)); do
    if check_health >"$WORK/health" 2>&1; then
      cat "$WORK/health"
      return 0
    fi
    sleep 3
  done
  cat "$WORK/health" >&2
  die "Readiness timed out. Run make status and check VM capacity and node logs."
}

check_health() {
  local pods classes failed=0
  verify_config || return 1
  if ! api_probe livez; then
    warn "Kubernetes API liveness check failed. Verify access and the server logs."
    return 1
  fi
  if ! api_probe readyz; then
    warn "Kubernetes API not ready. Inspect /readyz?verbose and the server logs."
    return 1
  fi
  log "Kubernetes API: $API live and ready"
  nodes_ready || failed=1
  controllers_ready || failed=1
  pods=$(lab_kubectl -n kube-system get pods -o json) || return 1
  log "System pods:"
  jq -r '.items[] | "  \(.metadata.name) \(.status.phase) \(if any(.status.conditions[]?; .type=="Ready" and .status=="True") then "Ready" else "" end)"' <<<"$pods"
  # Completed K3s installation Jobs leave successful pods with no Ready containers.
  if ! jq -e '(.items|length)>0 and all(.items[]; .status.phase=="Succeeded" or
      (.status.phase=="Running" and any(.status.conditions[]?; .type=="Ready" and .status=="True")))' <<<"$pods" >/dev/null; then
    warn "System pods still converging or unhealthy. Inspect kube-system and rerun make status."
    failed=1
  fi
  classes=$(lab_kubectl get storageclasses -o json) || return 1
  log "Storage classes: $(jq -r '[.items[].metadata.name] | join(", ")' <<<"$classes")"
  if ! jq -e 'any(.items[]; .metadata.name=="local-path")' <<<"$classes" >/dev/null; then
    warn "Missing local-path storage class."
    failed=1
  fi
  return "$failed"
}
