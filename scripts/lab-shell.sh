#!/bin/bash
# Helpers for commands you paste from the runbooks and labs. From the checkout
# root of a Bash or zsh terminal run: source scripts/lab-shell.sh
# Each one names the dedicated lab explicitly, so it never follows your current
# kubectl or Docker context. This file only defines functions.
lab() { kubectl --kubeconfig="$HOME/.kube/project2027.yaml" --context=k3d-project2027 "$@"; }
argo() { lab -n argocd "$@"; }
mon() { lab -n monitoring "$@"; }
logging() { lab -n logging "$@"; }
sealed() { lab -n sealed-secrets "$@"; }
workload() { lab -n platform-lab "$@"; }
lab_docker() { docker --context colima-project2027 "$@"; }

# Register a manual-sync Application and ask for one sync of main. Run it from
# the checkout root, after applying the matching file in projects/.
sync_app() {
  argo apply -f "environments/local/applications/$1.yaml" &&
    argo patch application "$1" --type=merge \
      -p '{"operation":{"sync":{"revision":"main","prune":false}}}'
}

# Wait for an Application. Check sync first, because a new Application can
# report Healthy for a moment before its pods start.
app_ready() {
  argo wait "application/$1" --for=jsonpath='{.status.sync.status}'=Synced --timeout=10m &&
    argo wait "application/$1" --for=jsonpath='{.status.health.status}'=Healthy --timeout=10m
}
