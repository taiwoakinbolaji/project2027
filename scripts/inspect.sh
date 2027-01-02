#!/bin/bash
# Inspect images, Pod security and certificates on the running lab. Read only.
set -euo pipefail
umask 077

# shellcheck source=scripts/live.sh
source "$(dirname "${BASH_SOURCE[0]}")/live.sh"

require_tools ruby jq

# Explicit live inspection only. CI never invokes this target or uses a cluster.
live_client() {
  make status >/dev/null
  [[ $(lab_kubectl config current-context) == "$KUBE_CONTEXT" ]] || die "Check the dedicated kubeconfig."
}

image_inventory() {
  live_client
  lab_kubectl get nodes -o custom-columns=NODE:.metadata.name,OS:.status.nodeInfo.operatingSystem,ARCH:.status.nodeInfo.architecture
  lab_kubectl get pods -A -o json | jq -r '
    .items[] as $p | $p.status as $s |
    ($p.spec | (.initContainers[]?, .containers[]?, .ephemeralContainers[]?)) as $c |
    ([$s | (.initContainerStatuses[]?, .containerStatuses[]?, .ephemeralContainerStatuses[]?) |
      select(.name==$c.name)][0]) as $status |
    [$p.metadata.namespace, ($p.metadata.ownerReferences[0].name // $p.metadata.name),
     $p.spec.nodeName, $c.name, $c.image, $status.image, $status.imageID] | @tsv' | sort -u
  docker --context "$DOCKER_NAME" ps --filter "name=k3d-$LAB-" -q |
    while read -r id; do
      docker --context "$DOCKER_NAME" inspect --format '{{.Name}} {{.Config.Image}} {{.Image}}' "$id"
    done
}

pod_security() {
  local ns level running version minor
  version=$(kubernetes_version)
  minor="v${version%.*}"
  live_client
  running=$(lab_kubectl version -o json | jq -er '.serverVersion.gitVersion')
  [[ $running == "$minor".* ]] || die "Review the PSA pin for $running before testing $minor."
  log "Current admission labels on $running"
  lab_kubectl get ns -o json | jq -r '.items[] |
    [.metadata.name, (.metadata.labels | to_entries | map(select(.key|startswith("pod-security.kubernetes.io/")) |
    (.key|split("/")|last)+"="+.value) | join(" "))] | @tsv'

  # Select fields explicitly. Do not log environment variables, commands,
  # arbitrary annotations or complete Pod objects.
  log "Workload, container, observed UID:GID (or requested), privileged, escalation, read-only root, seccomp, drop/add, host access"
  lab_kubectl get deploy,sts,ds,job,cronjob,pods -A -o json | jq -r '
    def flag: if . == null then "-" else tostring end;
    .items[] as $o |
    ($o.spec.jobTemplate.spec.template.spec // $o.spec.template.spec // $o.spec) as $p |
    ($p.containers + $p.initContainers + $p.ephemeralContainers)[] as $c |
    (($p.securityContext // {}) + ($c.securityContext // {})) as $s |
    ([$o.status | (.containerStatuses + .initContainerStatuses + .ephemeralContainerStatuses)[]? |
       select(.name==$c.name) | .user.linux][0]) as $user |
    [$o.metadata.namespace+"/"+$o.kind+"/"+$o.metadata.name,$c.name,
     (if $user then "\($user.uid):\($user.gid)" else "spec=\($s.runAsUser|flag):\($s.runAsGroup|flag)" end),
     ($s.privileged|flag),($s.allowPrivilegeEscalation|flag),($s.readOnlyRootFilesystem|flag),
     ($s.seccompProfile.type//"-"),(($s.capabilities.drop//[])|join(","))+"/"+(($s.capabilities.add//[])|join(",")),
     (["hostNetwork","hostPID","hostIPC"] | map(select(. as $key | $p[$key])) | join(",")),
     ([$c.ports[]?.hostPort | select(.!=null) | tostring] | join(",")),
     ([$c.volumeMounts[]? as $m | $p.volumes[]? | select(.name==$m.name and .hostPath) |
       .hostPath.path + (if $m.readOnly then ":ro" else ":rw" end)] | join(","))] | @tsv'
  log "Compatibility warnings for existing Pods only. No labels are saved."
  for ns in platform-lab argocd sealed-secrets logging monitoring; do
    for level in baseline restricted; do
      # Never propose a lower level for an already Restricted namespace.
      if [[ $level == baseline && ($ns == sealed-secrets || $ns == platform-lab) ]]; then continue; fi
      log "$ns $level:$minor"
      lab_kubectl label namespace "$ns" --overwrite --dry-run=server \
        "pod-security.kubernetes.io/enforce=$level" "pod-security.kubernetes.io/enforce-version=$minor" >/dev/null
    done
  done
}

certificate_status() {
  live_client
  require_tools openssl
  local ns name secret cert served anchor=$trust
  lab_kubectl -n cert-manager get deployments
  lab_kubectl -n cert-manager get deployments -o json |
    jq -e '(.items|length)==3 and all(.items[];.status.availableReplicas==1)' >/dev/null || die "Inspect cert-manager Pods."
  lab_kubectl get clusterissuer project2027
  lab_kubectl get clusterissuer project2027 -o json |
    jq -e 'any(.status.conditions[];.type=="Ready" and .status=="True")' >/dev/null || die "Issuer is not ready."
  lab_kubectl get certificates -A -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,START:.status.notBefore,END:.status.notAfter,RENEW:.status.renewalTime,REVISION:.status.revision'
  lab_kubectl -n cert-manager get secret project2027-ca -o 'jsonpath={.data.tls\.crt}' |
    openssl base64 -d -A | cmp -s - "$anchor" || die "Signing CA differs from the approved client anchor."
  openssl x509 -in "$anchor" -noout -subject -dates -fingerprint -sha256 -checkend 15552000
  lab_kubectl -n cert-manager get secret cert-manager-webhook-ca -o 'jsonpath={.data.ca\.crt}' |
    openssl base64 -d -A | openssl x509 -noout -subject -enddate -checkend 1209600
  for name in grafana prometheus alertmanager argocd; do
    ns=monitoring
    if [[ $name == argocd ]]; then ns=argocd; fi
    secret=$(lab_kubectl -n "$ns" get certificate "$name" -o json |
      jq -er 'select(any(.status.conditions[]; .type=="Ready" and .status=="True")) | .spec.secretName')
    # shellcheck disable=SC2016 # Go template variables belong to kubectl.
    [[ $(lab_kubectl -n "$ns" get secret "$secret" -o go-template='{{.type}} {{range $k,$v:=.data}}{{$k}} {{end}}') == "kubernetes.io/tls ca.crt tls.crt tls.key " ]] ||
      die "Check $ns/$secret type and keys."
    cert=$(lab_kubectl -n "$ns" get secret "$secret" -o 'jsonpath={.data.tls\.crt}' | openssl base64 -d -A)
    openssl verify -trusted "$anchor" -verify_hostname "$name.localhost" -purpose sslserver <<<"$cert"
    openssl x509 -noout -issuer -serial -ext subjectAltName -checkend 1209600 <<<"$cert"
    ruby -ropenssl -e '
      ca, leaf = [File.read(ARGV.first), STDIN.read].map { |pem| OpenSSL::X509::Certificate.new(pem) }
      abort "Review CA or leaf lifetime" unless leaf.not_after < ca.not_after &&
        leaf.not_before >= ca.not_before && leaf.not_after - leaf.not_before == 90 * 86400
    ' "$anchor" <<<"$cert"
    if [[ $1 == verify-https ]]; then
      served=$(openssl s_client -connect 127.0.0.1:8443 -servername "$name.localhost" -verify_return_error \
        -verify_hostname "$name.localhost" -CAfile "$anchor" </dev/null | openssl x509)
      [[ $served == "$cert" ]] || die "Traefik or Argo CD has not reloaded $secret."
    fi
  done
}

case "${1:-}" in
  image-inventory) image_inventory ;;
  pod-security) pod_security ;;
  certificate-status | verify-https) certificate_status "$1" ;;
  *) die "Unknown inspection. Run make help-all." ;;
esac
