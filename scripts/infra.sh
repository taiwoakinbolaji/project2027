#!/bin/bash
set -euo pipefail
umask 077

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# These modules share the settings and inspection results of this one invocation.
# Follow main() below to see which actions can change the VM or cluster.
# shellcheck source=scripts/common.sh
source "$HERE/common.sh"
# shellcheck source=scripts/colima.sh
source "$HERE/colima.sh"
# shellcheck source=scripts/cluster.sh
source "$HERE/cluster.sh"
# shellcheck source=scripts/kubernetes-runtime.sh
source "$HERE/kubernetes-runtime.sh"

cleanup() {
  if [[ -n "$STAGE" ]]; then rm -f -- "$STAGE"; fi
  rm -rf -- "${WORK:?}"
}

preflight() {
  /bin/bash "$HERE/helm-cli.sh" check
  log "Bash $BASH_VERSION"
  make --version | sed -n '1p'
  colima --version
  docker --version
  k3d version
  kubectl --context="$KUBE_CONTEXT" version --client
  jq --version
  ruby --version
  shellcheck --version | sed -n '2p'
  shfmt --version
  yamllint --version
  kubeconform -v
  pre-commit --version
  yamllint "$VM_YAML" "$CLUSTER_YAML"
  lab_k3d config migrate "$CLUSTER_YAML" "$WORK/schema.yaml"
}

main() {
  local action=${1:-} drift=0
  case "$action" in
    preflight | infra-up | cluster-create | cluster-start | cluster-stop | cluster-delete | kubeconfig | status | up | down) ;;
    *) die "Unknown action. Run make help-all." ;;
  esac
  require_tools colima docker k3d kubectl jq ruby lsof
  if [[ "$action" == preflight ]]; then require_tools make git shellcheck shfmt yamllint kubeconform pre-commit; fi
  [[ "$BASE" == /* ]] || die "Set COLIMA_HOME to an absolute directory."
  # Ignore the caller's Docker target until connect_docker verifies the lab socket.
  unset DOCKER_HOST DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH DOCKER_TLS COLIMA_PROFILE
  STAGE=""
  WORK=$(mktemp -d /private/tmp/project2027-infra.XXXXXXXX)
  trap cleanup EXIT
  read_settings
  case "$action" in
    preflight | up | cluster-create | cluster-start | kubeconfig | status)
      select_config
      log "Kubernetes: $KUBE_CONTEXT via $CONFIG"
      ;;
  esac
  if [[ "$action" == preflight ]]; then preflight; fi
  inspect_profile
  # Configuration drift blocks startup. Keep diagnostics and shutdown available
  # so an operator can investigate without first rewriting the profile.
  check_profile || drift=1
  if [[ "$VM_STATE" != Running && ("$action" == preflight || "$action" == up) ]]; then
    check_host_ports
  fi
  case "$action" in
    down | cluster-stop | cluster-delete)
      if [[ "$VM_STATE" != Running ]]; then
        [[ "$action" != cluster-delete ]] || die "Cannot verify deletion target while the VM is unavailable."
        log "Dedicated VM already inactive. Nothing stopped."
        return 0
      fi
      ;;
    status | preflight) ;;
    *) ((drift == 0)) || die "Reconcile Colima drift before starting or registering the lab." ;;
  esac

  if [[ "$action" == infra-up || "$action" == up ]]; then
    ensure_profile
    if [[ "$action" == infra-up ]]; then return 0; fi
  elif [[ "$VM_STATE" == Running ]]; then
    connect_docker || drift=1
  else
    log "Docker, K3d, Kubernetes API, nodes, pods and storage unavailable. Run make infra-up when ready."
    if [[ "$action" == preflight ]]; then return "$drift"; fi
    return 1
  fi

  # Only query K3d once the dedicated Docker engine has been identified.
  inspect_cluster
  case "$action" in
    down) stop_profile ;;
    cluster-stop) stop_cluster ;;
    cluster-delete) delete_cluster ;;
    preflight)
      case "$CLUSTER_STATE" in
        missing) check_creation ;;
        stopped)
          check_topology
          check_ports
          ;;
        running)
          check_topology
          check_binding
          ;;
        partial) die "Partial cluster. Inspect container logs." ;;
      esac
      return "$drift"
      ;;
    status)
      if [[ "$CLUSTER_STATE" != running ]]; then
        log "API, nodes, system pods and storage unavailable on $DOCKER_NAME. Check ownership before provisioning."
        return 1
      fi
      check_topology || drift=1
      check_binding
      check_health
      return "$drift"
      ;;
    kubeconfig | cluster-create | cluster-start | up)
      ((drift == 0)) || die "Reconcile VM settings before continuing."
      if [[ "$action" == kubeconfig ]]; then register_context; else ensure_cluster "$action"; fi
      ;;
  esac
}

main "$@"
