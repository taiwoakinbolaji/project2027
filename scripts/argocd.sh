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

# Compare the revision Argo CD actually evaluated, even on a feature branch.
# kubectl diff uses server dry runs. Include Argo's tracking IDs so a clean
# workload does not appear to lose its owner in the client-side apply preview.
nginx_diff() (
  local rev work
  rev=$(lab_kubectl -n argocd get application nginx -o json | jq -er '
    select(.spec.source.path=="applications/nginx" and .spec.source.targetRevision=="main") |
    .status.sync.revision | select(test("^[0-9a-f]{40}$"))') ||
    die "Check Nginx source and comparison status."
  log "Comparing live Nginx with $rev"
  work=$(mktemp -d)
  trap 'rm -rf -- "${work:?}"' EXIT
  git archive "$rev" applications/nginx | tar -x -C "$work" ||
    die "Fetch the compared revision with git fetch origin main."
  kubectl kustomize "$work/applications/nginx" |
    ruby -ryaml -e '
      YAML.load_stream(STDIN.read).each do |obj|
        meta = obj.fetch("metadata")
        group = obj.fetch("apiVersion").rpartition("/").first
        meta["annotations"] ||= {}
        meta["annotations"]["argocd.argoproj.io/tracking-id"] =
          "nginx:#{group}/#{obj.fetch("kind")}:#{meta.fetch("namespace")}/#{meta.fetch("name")}"
        puts YAML.dump(obj)
      end
    ' | lab_kubectl diff -f -
)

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
    # Install admission policy before the first hook Pod. Existing namespaces
    # stay operator-managed and require their own compatibility review.
    if [[ "$action" == install ]]; then
      namespace=$(lab_kubectl get namespace argocd --ignore-not-found -o name)
      if [[ -z "$namespace" ]]; then
        lab_kubectl create -f environments/local/namespaces/argocd/namespace.yaml
      fi
    fi
    argo_helm "$action" argocd "$work/chart.tgz" \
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
  argocd-diff)
    nginx_diff
    ;;
  argocd-verify | argocd-diagnose)
    app=$(lab_kubectl -n argocd get application nginx -o json)
    # A docs-only merge advances the comparison SHA without a new sync.
    jq '{policy:.spec.syncPolicy, compared:.status.sync.revision, sync:.status.sync.status,
      health:.status.health.status, active:(.operation!=null), conditions:.status.conditions,
      operation:(.status.operationState | {phase,finishedAt,retryCount,
        automated:.operation.initiatedBy.automated,revision:.syncResult.revision})}' <<<"$app"
    if [[ "$1" == argocd-verify ]]; then
      jq -e --arg rev "${REVISION:-}" '
        .operation==null and .status.sync.status=="Synced" and .status.health.status=="Healthy" and
        (.status.sync.revision | test("^[0-9a-f]{40}$")) and ($rev=="" or .status.sync.revision==$rev) and
        (.status.sync.comparedTo.source==.spec.source) and .spec.source.targetRevision=="main" and
        .spec.source.path=="applications/nginx" and .spec.project=="project2027" and
        all(.status.conditions[]?; .type | endswith("Error") | not) and
        (.status.resources | map(.kind) | sort)==["Deployment","Ingress","Service"] and
        all(.status.resources[]; .name=="nginx" and .namespace=="platform-lab" and
          .status=="Synced" and .requiresPruning!=true)' <<<"$app" >/dev/null ||
        die "Check the expected revision, sync and health with make argocd-diagnose."
      lab_kubectl -n platform-lab rollout status deployment/nginx --watch=false
    else
      jq '.status.resources' <<<"$app"
      lab_kubectl -n platform-lab get deploy,rs,pods,svc,ingress -l app.kubernetes.io/name=nginx
      lab_kubectl -n platform-lab get endpointslices -l kubernetes.io/service-name=nginx
      lab_kubectl -n platform-lab get events --field-selector involvedObject.name=nginx --sort-by=.lastTimestamp
    fi
    ;;
  argocd-dashboard)
    log "Fallback tunnel at https://argocd.localhost:${ARGOCD_PORT:-9090} (Ctrl-C to stop)"
    exec kubectl --kubeconfig="$CONFIG" --context="$KUBE_CONTEXT" -n argocd \
      port-forward --address 127.0.0.1 svc/argocd-server "${ARGOCD_PORT:-9090}:443"
    ;;
  *) die "Unknown action. Run make help-all." ;;
esac
