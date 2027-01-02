#!/bin/bash
# Shared by the infrastructure and validation scripts, which enable strict mode.
# Variables declared here are consumed in the other sourced modules.
# shellcheck disable=SC2034
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
LAB=project2027
DOCKER_NAME="colima-$LAB"
KUBE_CONTEXT="k3d-$LAB"
VM_YAML="$ROOT/infrastructure/local/colima.yaml"
CLUSTER_YAML="$ROOT/infrastructure/local/k3d-config.yaml"
BASE=${COLIMA_HOME:-$HOME/.colima}
PROFILE_DIR="$BASE/$LAB"

log() { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die() {
  printf 'Error: %s\n' "$*" >&2; exit 1
}

require_tools() {
  local tool missing=""
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
  done
  [[ -z "$missing" ]] || die "Missing tools:$missing. See docs/runbooks/infrastructure-setup.md."
}

# Parse YAML consistently on macOS and the Linux runner.
yaml_json() {
  ruby -ryaml -rjson -e '
    begin
      doc = YAML.safe_load(File.read(ARGV.first))
      abort "Expected a YAML mapping" unless doc.is_a?(Hash)
      puts JSON.generate(doc)
    rescue StandardError
      abort "Cannot parse #{ARGV.first} as safe YAML"
    end
  ' "$1"
}

# Use the Kubernetes patch from the K3s image even on runners without a cluster.
kubernetes_version() {
  yaml_json "$CLUSTER_YAML" | jq -er '
    .image | capture(":v(?<version>[0-9]+[.][0-9]+[.][0-9]+)-k3s[0-9]+@sha256:[a-f0-9]{64}$").version
  ' || die "Cannot derive Kubernetes version from the pinned K3s image in $CLUSTER_YAML."
}

# The workload writer cannot read or write Secrets. Bind a reviewed routing
# file to its exact bootstrap name for CI, first installation and rollback.
ALERT_POLICY="$ROOT/observability/prometheus/alertmanager.yaml"
alert_policy_name() {
  local digest
  digest=$(shasum -a 256 "$ALERT_POLICY") || return 1
  printf 'alertmanager-routes-%.16s\n' "$digest"
}

# Derive expected node counts, ports and timeouts from the same file K3d reads.
# Reject unsafe settings here, before a lifecycle command can act on them.
read_settings() {
  local cfg
  cfg=$(yaml_json "$CLUSTER_YAML")
  jq -e --arg lab "$LAB" '
    .metadata.name == $lab and .kind == "Simple" and
    .options.kubeconfig.updateDefaultKubeconfig == false and
    .options.kubeconfig.switchCurrentContext == false and
    .kubeAPI.host == "127.0.0.1" and .kubeAPI.hostIP == .kubeAPI.host and
    (.kubeAPI.hostPort | test("^[0-9]+$")) and
    (.options.k3d.timeout | test("^[1-9][0-9]*[ms]$")) and
    .options.k3d.wait == true and (.servers|type)=="number" and (.agents|type)=="number" and
    .servers >= 1 and .agents >= 0 and (.servers|floor)==.servers and (.agents|floor)==.agents and
    (.image | test("@sha256:[a-f0-9]{64}$")) and
    (.ports | length)>0 and all(.ports[]; .nodeFilters==["loadbalancer"] and
      (.port | test("^127[.]0[.]0[.]1:[0-9]+:[0-9]+/tcp$")))
  ' <<<"$cfg" >/dev/null || die "Check cluster identity, loopback ports, image pin, timeout and kubeconfig safety in $CLUSTER_YAML."
  SERVERS=$(jq -r .servers <<<"$cfg")
  AGENTS=$(jq -r .agents <<<"$cfg")
  EXPECTED=$((SERVERS + AGENTS))
  API=$(jq -r '"https://" + .kubeAPI.host + ":" + .kubeAPI.hostPort' <<<"$cfg")
  PORTS=$(jq -r '[.kubeAPI.hostPort, (.ports[].port | split(":")[1])] | join(",")' <<<"$cfg")
  # Compare the complete set of publications, including unexpected wildcard binds.
  BINDINGS=$(jq -r '["6443/tcp -> " + .kubeAPI.hostIP + ":" + .kubeAPI.hostPort,
    (.ports[].port | split(":") | .[2] + " -> " + .[0] + ":" + .[1])] | sort[]' <<<"$cfg")
  TIMEOUT=$(jq -r .options.k3d.timeout <<<"$cfg")
  WAIT_SECONDS=${TIMEOUT%?}
  if [[ "$TIMEOUT" == *m ]]; then WAIT_SECONDS=$((WAIT_SECONDS * 60)); fi
  DESIRED=$(yaml_json "$VM_YAML")
  jq -e '.autoActivate == false and .runtime == "docker" and .kubernetes.enabled == false' <<<"$DESIRED" >/dev/null ||
    die "Colima must use Docker with Kubernetes and automatic context activation disabled."
}

# Keep K3d's implicit kubeconfig handling (including deletion) away from user files.
lab_k3d() {
  KUBECONFIG="$WORK/isolated" k3d "$@"
}

lab_kubectl() {
  kubectl --kubeconfig="$CONFIG" --context="$KUBE_CONTEXT" --request-timeout=5s "$@"
}

# Installation and offline rendering use the same upstream archive.
fetch_argocd_chart() {
  local pin version checksum
  pin=$(yaml_json "$ROOT/bootstrap/argocd/chart.yaml")
  version=$(jq -er '.version | select(test("^[0-9]+[.][0-9]+[.][0-9]+$"))' <<<"$pin")
  checksum=$(jq -er '.sha256 | select(test("^[0-9a-f]{64}$"))' <<<"$pin")
  curl -fsSL --retry 3 "https://github.com/argoproj/argo-helm/releases/download/argo-cd-$version/argo-cd-$version.tgz" -o "$1"
  echo "$checksum  $1" | shasum -a 256 -c -
}

# Both bootstrap and CI use the chart revision recorded in the Application.
fetch_monitoring_chart() {
  local manifest version checksum
  manifest=$(yaml_json "$ROOT/environments/local/applications/monitoring.yaml")
  version=$(jq -er '.spec.sources[0].targetRevision | select(test("^[0-9]+[.][0-9]+[.][0-9]+$"))' <<<"$manifest")
  checksum=$(jq -er '.metadata.annotations["project2027.dev/chart-sha256"] | select(test("^[a-f0-9]{64}$"))' <<<"$manifest")
  curl -fsSL --retry 3 "https://github.com/prometheus-community/helm-charts/releases/download/kube-prometheus-stack-$version/kube-prometheus-stack-$version.tgz" -o "$1"
  echo "$checksum  $1" | shasum -a 256 -c - >&2
}
