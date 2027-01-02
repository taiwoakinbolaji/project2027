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
