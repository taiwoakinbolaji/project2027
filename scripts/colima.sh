#!/bin/bash

inspect_profile() {
  local inventory
  inventory=$(colima list --json) || die "Cannot list Colima profiles. Check COLIMA_HOME."
  VM_STATE=$(jq -ers --arg lab "$LAB" '
    [ .[] | if type=="array" then .[] else . end |
      if (.name | type) != "string" then error("unknown profile record") else . end |
      select(.name == $lab) ] |
    if length == 0 then "Missing" elif length == 1 then .[0].status else error("duplicate profile") end
  ' <<<"$inventory") || die "Unexpected Colima inventory. Inspect colima list --json."
  log "Colima $LAB: $VM_STATE"
  case "$VM_STATE" in
    Missing | Stopped | Running) ;;
    *) die "Unable to establish VM state. Inspect colima status --profile $LAB." ;;
  esac
}

check_profile() {
  local actual diff
  [[ ! -L "$PROFILE_DIR" && ! -L "$PROFILE_DIR/colima.yaml" ]] ||
    die "Refusing a linked profile directory or configuration: $PROFILE_DIR"
  if [[ ! -e "$PROFILE_DIR" && "$VM_STATE" == Missing ]]; then return 0; fi
  [[ -f "$PROFILE_DIR/colima.yaml" ]] || die "Existing profile lacks colima.yaml. Investigate $PROFILE_DIR before starting."
  actual=$(yaml_json "$PROFILE_DIR/colima.yaml") || die "Cannot read the existing profile safely."
  # Compare managed leaves only. paths(scalars) skips false-valued settings.
  diff=$(printf '%s\n%s\n' "$DESIRED" "$actual" | jq -rs '
    .[0] as $want | .[1] as $have |
    $want | paths(type != "object" and type != "array") as $p |
    select(getpath($p) != ($have | getpath($p))) |
    ($p|join(".")) as $key |
    if (["cpu","memory","disk","arch","vmType","mountType","runtime","autoActivate","kubernetes.enabled"] | index($key))
    then "\($key): expected \(getpath($p)), found \($have | getpath($p))"
    else "\($key): differs" end') || die "Cannot compare Colima settings."
  if [[ -n "$diff" ]]; then
    warn "Colima configuration drift in $PROFILE_DIR/colima.yaml"
    printf '%s\n' "$diff" >&2
    warn "Review and back up local settings before reconciling. See the drift section in docs/runbooks/infrastructure-automation.md."
    return 1
  fi
  log "Colima configuration: managed settings match"
}

connect_docker() {
  local status socket endpoint engine
  # A context can outlive its VM. Match the live profile socket to the context,
  # then check the daemon's own name before letting K3d use it.
  [[ "$VM_STATE" == Running ]] || die "Start the dedicated profile with make infra-up."
  status=$(colima status --profile "$LAB" --json) || die "Cannot read $LAB profile status."
  socket=$(jq -er 'select(.runtime=="docker") | .docker_socket' <<<"$status") ||
    die "Missing Colima Docker socket."
  endpoint=$(docker context inspect "$DOCKER_NAME" --format '{{.Endpoints.docker.Host}}') ||
    die "Inspect docker context ls. The $DOCKER_NAME context is unavailable."
  [[ "$endpoint" == unix:///* && "$socket" == "$endpoint" && -S "${endpoint#unix://}" ]] ||
    die "Docker endpoint mismatch or socket unavailable. Compare Colima status with docker context inspect $DOCKER_NAME."
  export DOCKER_HOST="$endpoint"
  engine=$(docker info --format '{{.Name}}') || die "Docker is unreachable at the verified socket."
  [[ "$engine" == "$DOCKER_NAME" ]] || die "Unexpected engine '$engine'. Expected $DOCKER_NAME. Check the profile hostname."
  log "Docker: $engine connected via $endpoint"
  if ! jq -e --argjson want "$DESIRED" '
      .cpu==$want.cpu and .memory==($want.memory*1073741824) and
      .disk==($want.disk*1073741824) and .arch==$want.arch and
      .mount_type==$want.mountType and .kubernetes==$want.kubernetes.enabled
    ' <<<"$status" >/dev/null; then
    warn "Live VM differs from requested resources, architecture, mount type or Kubernetes setting. Inspect colima status --profile $LAB --json."
    return 1
  fi
}

ensure_profile() {
  local contexts
  if [[ "$VM_STATE" == Missing ]]; then
    contexts=$(docker context ls --format '{{.Name}}')
    if grep -Fxq "$DOCKER_NAME" <<<"$contexts"; then
      die "Context $DOCKER_NAME already exists without a matching VM. Resolve ownership first."
    fi
    # Seed a new profile once. check_profile reports later edits for manual review.
    if [[ ! -e "$PROFILE_DIR" ]]; then
      mkdir -p "$BASE"
      mkdir "$PROFILE_DIR"
      cp -n "$VM_YAML" "$PROFILE_DIR/colima.yaml"
      cmp "$VM_YAML" "$PROFILE_DIR/colima.yaml"
      log "Initialised $PROFILE_DIR/colima.yaml"
    fi
  fi
  if [[ "$VM_STATE" != Running ]]; then
    colima start --profile "$LAB" --activate=false --save-config=false
    inspect_profile
  fi
  connect_docker
}

stop_profile() {
  local others
  # Stopping Colima also stops unrelated containers on this engine.
  others=$(docker ps --format '{{.Names}} {{.Label "k3d.cluster"}}' |
    awk -v lab="$LAB" 'NF && $2 != lab {print $1}')
  [[ -z "$others" ]] || die "Other containers are running in this VM. Inspect docker --context $DOCKER_NAME ps."
  stop_cluster
  others=$(docker ps --format '{{.Names}}')
  [[ -z "$others" ]] || die "Containers still running. Inspect docker --context $DOCKER_NAME ps before stopping the VM."
  colima stop --profile "$LAB"
  inspect_profile
  [[ "$VM_STATE" == Stopped ]] || die "Colima did not report a clean stop."
}
