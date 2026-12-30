#!/bin/bash
set -euo pipefail
umask 077
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
# Always use the dedicated file, even if the caller exported another KUBECONFIG.
export KUBECONFIG="$HOME/.kube/$LAB.yaml"
# Check the dedicated Colima socket, cluster, bindings and TLS endpoint first.
make status >/dev/null
CONFIG=$KUBECONFIG

argo_helm() {
  helm --kubeconfig "$CONFIG" --kube-context "$KUBE_CONTEXT" -n argocd "$@"
}

case "$1" in
  argocd-install | argocd-upgrade)
    /bin/bash scripts/helm-cli.sh check
    require_tools curl shasum
    action=${1#argocd-}
    # Repeating install should leave a deployed release alone. Only an explicit
    # upgrade applies new chart pins or values to that release.
    releases=$(argo_helm list --filter '^argocd$' -o json)
    if jq -e 'length > 0' <<<"$releases" >/dev/null; then
      jq -e 'length == 1 and .[0].status == "deployed" and (.[0].chart | startswith("argo-cd-"))' <<<"$releases" >/dev/null ||
        die "Inspect the existing release and Helm history before continuing."
      if [[ "$action" == install ]]; then
        log "Already installed. Use make argocd-upgrade for reviewed changes."
        exit 0
      fi
    fi
    work=$(mktemp -d)
    trap 'rm -rf -- "${work:?}"' EXIT
    fetch_argocd_chart "$work/chart.tgz"
    # The chart creates a TCP route. K3s supplies its API through Traefik.
    lab_kubectl get crd ingressroutetcps.traefik.io -o json |
      jq -e 'any(.spec.versions[]; .name=="v1alpha1" and .served)' >/dev/null ||
      die "Check Traefik TCP routing support before changing Argo CD."
    argo_helm "$action" argocd "$work/chart.tgz" --create-namespace \
      --values bootstrap/argocd/values.yaml --wait --timeout 6m --hide-notes
    ;;
  argocd-status)
    argo_helm list --filter '^argocd$'
    lab_kubectl -n argocd get deploy,sts,pods,svc
    lab_kubectl -n argocd get appprojects,applications
    lab_kubectl -n argocd get ingressroutetcp argocd-server
    for component in deployment/argocd-{redis,repo-server,server} statefulset/argocd-application-controller; do
      lab_kubectl -n argocd rollout status "$component" --watch=false
    done
    ;;
  argocd-dashboard)
    log "Fallback tunnel at https://argocd.localhost:${ARGOCD_PORT:-9090} (Ctrl-C to stop)"
    exec kubectl --kubeconfig="$CONFIG" --context="$KUBE_CONTEXT" -n argocd \
      port-forward --address 127.0.0.1 svc/argocd-server "${ARGOCD_PORT:-9090}:443"
    ;;
  *) die "Unknown action. Run make help-all." ;;
esac
