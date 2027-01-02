#!/bin/bash
# Sourced by the scripts that read or change the running lab. Every call uses
# the dedicated kubeconfig, the private operator files and the lab CA.
# shellcheck disable=SC2034
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cd "$ROOT" || exit 1
CONFIG="$HOME/.kube/$LAB.yaml"
export KUBECONFIG="$CONFIG"
private="$HOME/.config/project2027/monitoring"
trust="$HOME/.config/project2027/project2027-ca.crt"

mon() { lab_kubectl -n monitoring "$@"; }

api() {
  curl -q --noproxy '*' --netrc-file "${3:-$private/netrc}" --cacert "$trust" \
    --max-time 15 -fsS "https://$1.localhost:8443$2"
}
