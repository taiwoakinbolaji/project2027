#!/bin/bash
# Invoked through symlinks in a private PATH. Unexpected commands fail closed.
set -euo pipefail
tool=${0##*/}
printf '%s %s\n' "$tool" "$*" >>"$STATE/calls"
case "$tool" in
  helm)
    [[ "$1" == version ]] || exit 95
    echo v0.0.0
    ;;
  colima)
    [[ "$1" == list || "$*" == *"--profile project2027"* ]] || exit 80
    case "$1" in
      list)
        vm=$(cat "$STATE/vm")
        echo '{"name":"default","status":"Running"}'
        if [[ "$vm" != Missing ]]; then printf '{"name":"project2027","status":"%s"}\n' "$vm"; fi
        ;;
      start) echo Running >"$STATE/vm" ;;
      stop) echo Stopped >"$STATE/vm" ;;
      ssh) echo 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*' ;;
      status)
        printf '{"docker_socket":"unix://%s/socket","runtime":"docker","cpu":4,"arch":"aarch64","memory":8589934592,"disk":107374182400,"mount_type":"virtiofs","kubernetes":false}\n' "$STATE"
        ;;
      *) exit 81 ;;
    esac
    ;;
  docker)
    case "$1 $2" in
      'context inspect')
        [[ "$3" == colima-project2027 ]] || exit 82
        printf 'unix://%s/%s\n' "$STATE" "${SOCKET_NAME:-socket}"
        ;;
      'context ls') echo default ;;
      *)
        [[ "$DOCKER_HOST" == "unix://$STATE/socket" && -z "${DOCKER_CONTEXT:-}" ]] || exit 83
        case "$1" in
          info) echo "${ENGINE:-colima-project2027}" ;;
          port)
            [[ "$2" == k3d-project2027-serverlb ]] || exit 84
            echo "80/tcp -> ${HTTP_BIND:-127.0.0.1:8080}"
            echo "443/tcp -> 127.0.0.1:8443"
            echo "6443/tcp -> ${PUBLICATION:-127.0.0.1:6445}"
            ;;
          ps | volume | network) echo "${FOREIGN:-}" ;;
          *) exit 84 ;;
        esac
        ;;
    esac
    ;;
  lsof)
    if [[ -n "${BUSY:-}" ]]; then
      echo 'other listener'; exit 0
    fi
    exit 1
    ;;
  k3d)
    [[ "$DOCKER_HOST" == "unix://$STATE/socket" && -z "${DOCKER_CONTEXT:-}" &&
      -z "${DOCKER_TLS_VERIFY:-}" && "$KUBECONFIG" == */isolated ]] || exit 85
    case "$1 $2" in
      'cluster list')
        case "$(cat "$STATE/cluster")" in
          missing) echo '[]' ;;
          running) echo '[{"name":"project2027","serversCount":1,"serversRunning":1,"agentsCount":2,"agentsRunning":2,"hasLoadbalancer":true,"nodes":[{"role":"loadbalancer","State":{"Running":true}}]}]' ;;
          stopped) echo '[{"name":"project2027","serversCount":1,"serversRunning":0,"agentsCount":2,"agentsRunning":0,"hasLoadbalancer":true,"nodes":[]}]' ;;
          *) exit 86 ;;
        esac
        ;;
      'cluster create')
        [[ "$3" == --config && "$4" == "$REPO/infrastructure/local/k3d-config.yaml" ]] || exit 87
        echo running >"$STATE/cluster"
        ;;
      'cluster start' | 'cluster stop' | 'cluster delete')
        [[ "$3" == project2027 ]] || exit 88
        case "$2" in
          start) echo running >"$STATE/cluster" ;;
          stop)
            [[ -z "${STOP_FAIL:-}" ]] || exit 1
            echo stopped >"$STATE/cluster"
            ;;
          delete)
            [[ "$HOME" == "${KUBECONFIG%/isolated}" ]] || exit 94
            echo missing >"$STATE/cluster"
            ;;
        esac
        ;;
      'kubeconfig merge')
        [[ "$3" == project2027 && "$4" == --output && "$5" == "$STATE/"* && "$*" == *"--kubeconfig-switch-context=false"* ]] || exit 89
        if [[ ! -s "$5" ]]; then echo '{}' >"$5"; fi
        jq --arg api "${FAKE_API:-https://127.0.0.1:6445}" '
          .apiVersion="v1" | .kind="Config" |
          .["current-context"] //= "k3d-project2027" |
          .contexts = ([.contexts[]? | select(.name!="k3d-project2027")] +
             [{"name":"k3d-project2027","context":{"cluster":"k3d-project2027","user":"admin@k3d-project2027"}}]) |
          .clusters = ([.clusters[]? | select(.name!="k3d-project2027")] +
             [{"name":"k3d-project2027","cluster":{"server":$api}}]) |
          .users = ([.users[]? | select(.name!="admin@k3d-project2027")] +
             [{"name":"admin@k3d-project2027","user":{}}])' "$5" >"$STATE/merged"
        cat "$STATE/merged" >"$5"
        ;;
      *) exit 90 ;;
    esac
    ;;
  kubectl)
    [[ "$1" == --kubeconfig="$STATE/"* && "$2" == --context=k3d-project2027 ]] || exit 91
    case "$4 $5" in
      # Only the local config parser may be used. Never contact a server.
      'config view' | 'config get-contexts') exec "$LOCAL_KUBECTL" "$@" ;;
      'get --raw=/livez')
        [[ -z "${LIVE_FAIL:-}" ]] || exit 1
        echo ok
        ;;
      'get --raw=/readyz')
        [[ -z "${API_FAIL:-}" ]] || exit 1
        echo ok
        ;;
      'get nodes')
        jq -n --argjson count "${NODE_COUNT:-3}" --arg pressure "${PRESSURE:-False}" '
          {items:[range($count) | {metadata:{name:("node-"+tostring)},
            status:{conditions:[{type:"Ready",status:"True"},{type:"DiskPressure",status:$pressure}]}}]}'
        ;;
      '-n kube-system')
        case "$6 $7" in
          'get deployments,daemonsets')
            jq -n --arg missing "${MISSING_DEPLOYMENT:-}" --argjson ready "${LB_READY:-3}" '
              {items: ([["coredns","metrics-server","local-path-provisioner","traefik"][] |
                select(.!=$missing) | {kind:"Deployment",metadata:{name:.},spec:{replicas:1},status:{availableReplicas:1}}] +
                [{kind:"DaemonSet",metadata:{labels:{"svccontroller.k3s.cattle.io/svcname":"traefik"}},
                  status:{desiredNumberScheduled:3,numberReady:$ready}}])}'
            ;;
          'get pods')
            printf '{"items":[{"metadata":{"name":"dns"},"status":{"phase":"%s","conditions":[{"type":"Ready","status":"True"}]}},{"metadata":{"name":"install"},"status":{"phase":"Succeeded"}}]}\n' "${POD_PHASE:-Running}"
            ;;
          *) exit 92 ;;
        esac
        ;;
      'get storageclasses') printf '{"items":[{"metadata":{"name":"%s"}}]}\n' "${CLASS:-local-path}" ;;
      *) exit 92 ;;
    esac
    ;;
  *) exit 93 ;;
esac
