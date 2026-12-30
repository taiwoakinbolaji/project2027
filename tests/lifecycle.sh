#!/bin/bash
set -euo pipefail
umask 077
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
STATE=$(mktemp -d /private/tmp/project2027-test.XXXXXXXX)
trap 'rm -rf -- "${STATE:?}"' EXIT
LOCAL_KUBECTL=$(command -v kubectl)
export REPO STATE LOCAL_KUBECTL
export HOME="$STATE/home" COLIMA_HOME="$STATE/custom home" KUBECONFIG="$STATE/client/config"
# Deliberately inherit a wrong Docker target. The mocks reject calls unless
# the lifecycle code clears these overrides and discovers the lab socket.
export DOCKER_CONTEXT=wrong DOCKER_HOST=unix:///wrong DOCKER_TLS_VERIFY=1
mkdir -p "$STATE/bin" "$HOME" "$STATE/client"
export PATH="$STATE/bin:$PATH"
[[ -x "$REPO/tests/mock.sh" ]] || exit 1
for tool in colima docker k3d kubectl lsof helm; do
  ln -s "$REPO/tests/mock.sh" "$STATE/bin/$tool"
  [[ "$(command -v "$tool")" == "$STATE/bin/$tool" ]] || exit 1
done
# The socket inode exercises the real -S check. No daemon accepts connections.
ruby -rsocket -e 'UNIXServer.new(ARGV[0]).close' "$STATE/socket"
cd "$STATE"
script="$REPO/scripts/infra.sh"
count=0

fail() {
  cat "$STATE/result" >&2
  echo "FAIL: $*" >&2
  exit 1
}
run() {
  local expected=$1 action=$2 description=$3 rc=0
  : >"$STATE/calls"
  /bin/bash "$script" "$action" >"$STATE/result" 2>&1 <<<"${ANSWER:-}" || rc=$?
  [[ "$rc" == "$expected" ]] || fail "$description (exit $rc)"
  if [[ "$action" != cluster-delete ]]; then absent 'cluster delete'; fi
  count=$((count + 1))
  printf 'ok %d - %s\n' "$count" "$description"
}
contains() { grep -Fq -- "$1" "$STATE/result" || fail "Missing diagnostic $1"; }
called() { grep -Fq -- "$1" "$STATE/calls" || fail "Missing call $1"; }
absent() { if grep -Fq -- "$1" "$STATE/calls"; then fail "Unexpected call $1"; fi; }

# Scenarios share the mock VM and cluster state. Each run resets only the call
# log, so the next invocation can test reuse, shutdown or recovery.
echo Missing >vm
echo missing >cluster
mkdir minimal
ln -s /usr/bin/dirname minimal/dirname
ln -s /usr/bin/grep minimal/grep
PATH="$STATE/minimal" run 1 status 'missing dependencies'
contains 'Missing tools'
run 1 preflight 'preflight refuses a mismatched Helm client without installation'
contains 'Run make install-helm'
called 'helm version'
absent 'colima '
# The old Make target must run the same preflight and propagate its failure.
if make -C "$REPO" doctor >"$STATE/result" 2>&1; then fail 'doctor ignored the Helm mismatch'; fi
contains 'Run make install-helm'
absent 'colima '
run 1 status 'missing profile is reported'
absent 'colima start'
run 0 infra-up 'new VM from repository configuration in a custom home'
cmp "$COLIMA_HOME/project2027/colima.yaml" "$REPO/infrastructure/local/colima.yaml"
run 0 infra-up 'running VM is reused'
absent 'colima start'
echo Stopped >vm
run 1 status 'stopped profile is reported'
absent 'colima start'
run 0 infra-up 'stopped VM resumes'
called 'colima start --profile project2027'
SOCKET_NAME=other run 1 up 'socket mismatch'
contains 'endpoint mismatch'
absent 'k3d cluster'
ENGINE=other run 1 up 'wrong Docker daemon'
contains 'Unexpected engine'
run 1 cluster-start 'missing cluster cannot be started'
absent 'cluster create'
BUSY=yes run 1 up 'occupied port prevents duplicate cluster'
contains 'in use'
absent 'cluster create'
KUBECONFIG="$STATE/one:$STATE/two" run 1 up 'ambiguous kubeconfig'
absent 'colima start'
KUBECONFIG="$REPO/bad.yaml" run 1 kubeconfig 'repository credential destination refused'
run 0 up 'create a missing cluster and generate isolated access'
called 'cluster create --config'
called 'kubeconfig merge'
run 0 up 'healthy cluster is verified without recreation'
absent 'cluster create'
absent 'cluster start'
called 'get --raw=/readyz'
run 0 status 'status accepts completed bootstrap pods'
absent 'kubeconfig merge'
mkdir "$HOME/.kube"
echo 'unrelated client file' >"$HOME/.kube/config"
KUBECONFIG='' run 0 kubeconfig 'default registration uses the dedicated file'
[[ -s "$HOME/.kube/project2027.yaml" && "$(cat "$HOME/.kube/config")" == 'unrelated client file' ]] || fail 'wrong default destination'
KUBECONFIG='' run 0 status 'default health checks use the dedicated file'
called "--kubeconfig=$HOME/.kube/project2027.yaml"
echo missing >cluster
run 1 cluster-create 'existing context prevents creation on an empty engine'
contains 'already exists'
absent 'cluster create'
echo running >cluster
PUBLICATION=127.0.0.1:6443 run 1 status 'incorrect API publication'
absent 'get --raw=/readyz'
HTTP_BIND=0.0.0.0:8080 run 1 up 'wildcard ingress blocks client registration'
absent 'kubeconfig merge'
jq '.clusters[0].cluster."insecure-skip-tls-verify"=true' "$KUBECONFIG" >insecure
KUBECONFIG="$STATE/insecure" run 1 status 'insecure client configuration is refused'
contains 'TLS verification disabled'
absent 'get --raw=/readyz'
KUBECONFIG="$STATE/nonexistent" run 1 status 'missing kubeconfig file'
contains 'make kubeconfig'
echo stopped >cluster
run 0 cluster-create 'resume a stopped cluster without recreation'
called 'cluster start project2027'
absent 'cluster create'
echo '{"apiVersion":"v1","kind":"Config","current-context":"prior","contexts":[{"name":"prior","context":{"cluster":"prior","user":"prior"}}],"clusters":[{"name":"prior","cluster":{"server":"https://original.invalid"}}],"users":[{"name":"prior","user":{"token":"fixture"}}]}' >"$KUBECONFIG"
run 1 status 'missing Kubernetes context'
contains 'make kubeconfig'
run 0 kubeconfig 'merge into custom file and preserve unrelated credentials'
jq -e '.["current-context"]=="prior" and any(.users[]; .name=="prior" and .user.token=="fixture")' "$KUBECONFIG" >/dev/null
backup=$(find "$STATE/client" -name '.project2027-backup.*' -type f -print)
jq -e '.["current-context"]=="prior" and (.contexts|length)==1' "$backup" >/dev/null
cp "$KUBECONFIG" saved
FAKE_API=https://wrong.invalid run 1 kubeconfig 'unexpected generated URL leaves original intact'
cmp saved "$KUBECONFIG"
LIVE_FAIL=yes run 1 status 'failed API liveness'
contains 'liveness check failed'
absent 'get nodes'
API_FAIL=yes run 1 status 'failed API readiness'
contains 'not ready'
NODE_COUNT=2 run 1 status 'node count mismatch'
contains 'expected 3'
PRESSURE=True run 1 status 'Ready nodes under disk pressure'
contains 'DiskPressure'
MISSING_DEPLOYMENT=coredns run 1 status 'missing CoreDNS with otherwise ready pods'
contains 'Deployment/coredns'
LB_READY=2 run 1 status 'incomplete Traefik ServiceLB coverage'
contains 'Traefik ServiceLB DaemonSet'
POD_PHASE=Pending run 1 status 'unhealthy system pods'
CLASS=other run 1 status 'absent local-path storage'
contains 'Missing local-path'
# Exercise a timeout using a temporary checkout with a shorter wait budget.
mkdir -p "$STATE/short/infrastructure"
cp -R "$REPO/scripts" "$STATE/short/"
cp -R "$REPO/infrastructure/local" "$STATE/short/infrastructure/"
sed 's/timeout: 5m/timeout: 1s/' "$REPO/infrastructure/local/k3d-config.yaml" >"$STATE/short/infrastructure/local/k3d-config.yaml"
script="$STATE/short/scripts/infra.sh" API_FAIL=yes run 1 cluster-start 'bounded readiness timeout'
contains 'Readiness timed out'
echo 'extraDefault: true' >>"$COLIMA_HOME/project2027/colima.yaml"
run 0 status 'unmanaged Colima defaults ignored'
sed 's/^cpu: 4/cpu: 2/' "$REPO/infrastructure/local/colima.yaml" >"$COLIMA_HOME/project2027/colima.yaml"
run 1 up 'profile drift blocks start and preserves local settings'
contains 'cpu: expected 4, found 2'
grep -q '^cpu: 2' "$COLIMA_HOME/project2027/colima.yaml"
echo Stopped >vm
sed 's/^autoActivate: false/autoActivate: true/' "$REPO/infrastructure/local/colima.yaml" >"$COLIMA_HOME/project2027/colima.yaml"
run 1 infra-up 'automatic Docker context activation drift blocks VM startup'
contains 'autoActivate: expected false, found true'
absent 'colima start'
echo Running >vm
sed 's/enabled: false/enabled: true/' "$REPO/infrastructure/local/colima.yaml" >"$COLIMA_HOME/project2027/colima.yaml"
run 1 up 'built-in Kubernetes drift blocks cluster operations'
contains 'kubernetes.enabled: expected false, found true'
absent 'k3d cluster'
cp "$REPO/infrastructure/local/colima.yaml" "$COLIMA_HOME/project2027/colima.yaml"
ANSWER=project2027 run 1 cluster-delete 'name alone cannot confirm data loss'
absent 'cluster delete'
STOP_FAIL=yes run 1 down 'failed cluster stop blocks VM shutdown'
absent 'colima stop'
FOREIGN=unrelated run 1 down 'another workload blocks VM shutdown'
absent 'colima stop'
run 0 down 'cluster stops before the VM'
[[ "$(grep -E 'k3d cluster stop|colima stop' calls | cut -d' ' -f1 | paste -sd, -)" == k3d,colima ]] || fail 'wrong stop order'
run 0 down 'second shutdown is a no-op'
absent 'colima stop'
echo Running >vm
ANSWER='DELETE project2027 AND LOSE DATA' run 0 cluster-delete 'confirmed simulated deletion retains user config'
called 'cluster delete project2027'
cmp saved "$KUBECONFIG"
echo "$count simulated lifecycle tests passed."
