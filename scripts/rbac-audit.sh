#!/bin/bash
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT"
CONFIG="$HOME/.kube/$LAB.yaml"
export KUBECONFIG="$CONFIG"
# Reuse the VM, engine, cluster ownership and API readiness checks.
make status >/dev/null
[[ $(lab_kubectl config current-context) == "$KUBE_CONTEXT" ]] || die "Unexpected dedicated context."

log "ServiceAccounts (unset inherits the API default)"
lab_kubectl get sa -A -o custom-columns='NS:.metadata.namespace,ACCOUNT:.metadata.name,AUTOMOUNT:.automountServiceAccountToken'
log "Bindings: namespace (- means cluster), binding, role, subjects"
lab_kubectl get rolebindings,clusterrolebindings -A -o json | jq -r '
  .items[] | [.metadata.namespace // "-", .metadata.name, (.roleRef.kind+"/"+.roleRef.name),
  ([.subjects[]? | .kind+"/"+(.namespace//"-")+"/"+.name]|join(","))] | @tsv'
log "Review flags (rules alone do not grant access): scope, role, groups, resources, verbs, names"
lab_kubectl get roles,clusterroles -A -o json | jq -r '
  .items[] as $role | $role.rules[]? |
  select(any((.apiGroups + .resources + .nonResourceURLs + .verbs)[]?;
    test("[*]|^(secrets|pods/(exec|attach|portforward|ephemeralcontainers)|serviceaccounts/token|nodes/proxy|impersonate|bind|escalate|.*webhookconfigurations)$")) or
    (any(.resources[]?;test("^(pods|deployments|daemonsets|statefulsets|(cluster)?role(s|bindings))$")) and
     any(.verbs[]?;IN("create","update","patch","delete")))) |
  [$role.metadata.namespace // "-", $role.metadata.name, ((.apiGroups//[])|join(",")),
   ((.resources//.nonResourceURLs//[])|join(",")), (.verbs|join(",")), ((.resourceNames//[])|join(","))] | @tsv'

# Admission has already resolved Pod overrides and ServiceAccount defaults.
# Report only the projection parameters and mount consumers, never file contents.
log "Pods: namespace, pod, account, phase, projected seconds/audience, containers with projection"
lab_kubectl get pods -A -o json | jq -r '
  .items[] | [.spec.volumes[]? as $v | $v.projected.sources[]?.serviceAccountToken |
    select(.) | {name:$v.name,ttl:.expirationSeconds,aud:(.audience//"API default")}] as $tokens |
  [.metadata.namespace,.metadata.name,.spec.serviceAccountName,.status.phase,
    ($tokens|map("\(.ttl)/\(.aud)")|join(",")),
    ([.spec | (.containers + .initContainers + .ephemeralContainers)[] |
      select(any(.volumeMounts[]?; .name as $n | any($tokens[];.name==$n))) | .name]|join(","))] | @tsv'
# Server-side type filtering and table output only. Never request Secret JSON.
legacy=$(lab_kubectl get secrets -A --field-selector=type=kubernetes.io/service-account-token --no-headers)
if [[ -n $legacy ]]; then
  warn "Review legacy token objects (namespace/name):"
  awk '{print $1 "/" $2}' <<<"$legacy"
else
  log "No legacy ServiceAccount token Secrets found."
fi

# A denied review prints "no" and returns 1. A transport error, missing
# identity or forbidden impersonation must never count as a passing denial.
failures=0
check() {
  local expected=$1 id=$2 ns=$3 answer rc=0
  local scope=(--namespace "$ns")
  if [[ $ns == cluster ]]; then scope=(--all-namespaces); fi
  shift 3
  answer=$(lab_kubectl --as="system:serviceaccount:${id%/*}:${id#*/}" \
    --as-group=system:authenticated --as-group=system:serviceaccounts \
    --as-group="system:serviceaccounts:${id%/*}" auth can-i "${scope[@]}" "$@") || rc=$?
  case "$rc:$answer" in
    0:yes | 1:no) ;;
    *) die "Access review failed for $id $ns $*" ;;
  esac
  log "$answer $id in $ns: $*"
  if [[ $expected == review ]]; then
    if [[ $answer == yes ]]; then warn "Sensitive controller access: $id $ns $*"; fi
  elif [[ $answer != "$expected" ]]; then
    warn "Expected $expected for $id $ns $*"
    failures=$((failures + 1))
  fi
}

log "Effective permissions on the fully bootstrapped lab"
accounts=$(lab_kubectl get sa -A -o json | jq -r '.items[]|.metadata.namespace+"/"+.metadata.name')
while read -r expected id ns verb resource option; do
  grep -Fxq "$id" <<<"$accounts" || die "Missing account $id. Check bootstrap and chart versions."
  check "$expected" "$id" "$ns" "$verb" "$resource" ${option:+"$option"}
done <<'REVIEWS'
yes argocd/argocd-application-controller platform-lab patch deployments.apps/nginx
yes argocd/argocd-application-controller monitoring watch sealedsecrets.bitnami.com
yes argocd/argocd-application-controller monitoring patch statefulsets.apps/tempo
no argocd/argocd-application-controller monitoring patch statefulsets.apps/prometheus-lab-prometheus
no argocd/argocd-application-controller monitoring get secrets/metrics-auth
no argocd/argocd-application-controller platform-lab delete deployments.apps/nginx
no argocd/argocd-application-controller kube-system patch deployments.apps/traefik
no argocd/argocd-application-controller monitoring create rolebindings.rbac.authorization.k8s.io
no argocd/argocd-application-controller monitoring update roles.rbac.authorization.k8s.io
no argocd/argocd-application-controller cluster create clusterrolebindings.rbac.authorization.k8s.io
no argocd/argocd-application-controller cluster escalate clusterroles.rbac.authorization.k8s.io
no argocd/argocd-application-controller cluster bind clusterroles.rbac.authorization.k8s.io/cluster-admin
no argocd/argocd-application-controller monitoring impersonate serviceaccounts
no argocd/argocd-application-controller monitoring create serviceaccounts --subresource=token
no argocd/argocd-application-controller cluster patch mutatingwebhookconfigurations.admissionregistration.k8s.io
no argocd/argocd-application-controller cluster update validatingwebhookconfigurations.admissionregistration.k8s.io
yes argocd/argocd-server platform-lab get pods
no argocd/argocd-server platform-lab create pods --subresource=exec
no argocd/argocd-repo-server argocd list secrets
no argocd/default argocd list secrets
yes monitoring/lab-operator monitoring update statefulsets.apps
yes monitoring/lab-operator monitoring update prometheuses.monitoring.coreos.com --subresource=status
no monitoring/lab-operator sealed-secrets list secrets
yes monitoring/lab-prometheus monitoring list endpointslices.discovery.k8s.io
yes monitoring/lab-prometheus cluster get nodes --subresource=metrics
no monitoring/lab-prometheus cluster get nodes --subresource=proxy
no monitoring/lab-prometheus monitoring list secrets
yes monitoring/node-metrics cluster create tokenreviews.authentication.k8s.io
yes monitoring/node-metrics cluster create subjectaccessreviews.authorization.k8s.io
no monitoring/node-metrics monitoring get secrets/node-metrics-tls
yes monitoring/monitoring-kube-state-metrics monitoring list deployments.apps
no monitoring/monitoring-kube-state-metrics monitoring patch deployments.apps
no monitoring/monitoring-grafana monitoring get secrets/grafana-admin
no monitoring/lab-alertmanager monitoring list secrets
no monitoring/tempo monitoring list pods
no logging/alloy logging list pods
no logging/loki logging list secrets
yes sealed-secrets/sealed-secrets sealed-secrets list secrets
yes sealed-secrets/sealed-secrets monitoring update secrets/metrics-auth
yes sealed-secrets/sealed-secrets monitoring update sealedsecrets.bitnami.com --subresource=status
no sealed-secrets/sealed-secrets sealed-secrets delete secrets
no argocd/argocd-application-controller sealed-secrets list secrets
no sealed-secrets/sealed-secrets monitoring get secrets/grafana-admin
no sealed-secrets/sealed-secrets monitoring create secrets
no sealed-secrets/sealed-secrets monitoring list secrets
no sealed-secrets/sealed-secrets argocd list secrets
yes kube-system/traefik platform-lab list ingresses.networking.k8s.io
yes kube-system/traefik monitoring watch endpointslices.discovery.k8s.io
review kube-system/traefik sealed-secrets list secrets
no kube-system/traefik monitoring update secrets/metrics-auth
no platform-lab/default platform-lab create pods
no platform-lab/default platform-lab get secrets
no platform-lab/default platform-lab create pods --subresource=attach
no platform-lab/default platform-lab create pods --subresource=portforward
no platform-lab/default platform-lab patch pods --subresource=ephemeralcontainers
no platform-lab/default monitoring list secrets
yes cert-manager/cert-manager monitoring create secrets
no cert-manager/cert-manager cert-manager update secrets/project2027-ca
no cert-manager/cert-manager platform-lab create secrets
no cert-manager/cert-manager-webhook cert-manager get secrets/project2027-ca
no argocd/argocd-application-controller cert-manager list secrets
no argocd/argocd-application-controller monitoring create certificaterequests.cert-manager.io
no platform-lab/default monitoring create certificates.cert-manager.io
review cert-manager/cert-manager cluster list secrets
review cert-manager/cert-manager-cainjector cert-manager list secrets
REVIEWS
# Optional before pilot registration. A missing account after registration is a failure.
pilot=$(lab_kubectl -n argocd get application security-events --ignore-not-found -o name)
for account in logging/audit-reader logging/falco-pilot; do
  if grep -Fxq "$account" <<<"$accounts"; then
    check no "$account" logging list secrets
    check no "$account" logging create pods
    check no "$account" cluster get nodes --subresource=proxy
  elif [[ -n $pilot ]]; then
    die "Missing registered pilot account $account."
  fi
done
((failures == 0)) || die "$failures unexpected decisions. Investigate before changing any grants."
log "Expected access decisions verified. Review sensitive grants separately."
