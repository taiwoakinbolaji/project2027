# Shut down and rebuild the lab

Two jobs, with the commands in order. Run one block at a time from the
checkout root and stop if a command fails.

| You want to | Follow | Your data |
| --- | --- | --- |
| Turn everything off, including Colima, and back on later | [Part A](#part-a-turn-everything-off-and-on) | Kept |
| Delete everything, including Colima, and rebuild from this repository | [Part B](#part-b-delete-everything-and-rebuild) | Metrics, logs, traces and Grafana changes are lost |

Run this first in every new terminal.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
source scripts/lab-shell.sh
set -o pipefail
```

**Not yet proven.** Part B joins the install steps from the other runbooks.
It was checked offline and has never been run from start to finish.
Use Part A unless you really want a clean rebuild.

## Part A: turn everything off and on

**Off.** This stops the workloads, the three K3d nodes and the Colima VM.

```sh
make down
colima list
```

Expect `project2027` to show `Stopped`. A Colima profile named `default` is
not part of this lab. To stop it too, run `colima stop --profile default`.

**On.**

```sh
make up
make status
```

Expect three Ready nodes. Wait a few minutes for the pods, then check the apps.

```sh
make urls
make argocd-verify
make monitoring-targets
```

`make urls` prints the address of Grafana, Argo CD, Prometheus and the rest,
and shows `ready` for each one that answers.

## Part B: delete everything and rebuild

Use the same Mac. For a lost or new Mac start with
[disaster recovery](disaster-recovery.md#recovery-decisions).

**Never delete these.** The rebuild needs them and Git does not have them:

- the folder `~/.config/project2027` (passwords, certificates and backups)
- the `project2027` items in your login Keychain

### 1. Back up

Argo CD deploys from `main` on GitHub. Work that is not merged is not rebuilt.

```sh
git switch main && git pull --ff-only && git status --short
make status && make backup && make backup-verify && make restore-test && make ca-verify
```

Expect no changed files and every check to pass. Then compare your sealing
keys with the newest key backup.

```sh
ls ~/.config/project2027/backups/sealed-secrets-backup-*.dmg
sealed get secrets -l sealedsecrets.bitnami.com/sealed-secrets-key=active \
  -o custom-columns='NAME:.metadata.name,CREATED:.metadata.creationTimestamp'
```

Every key must be older than the date in the newest file name. If one is
newer, [make a new key backup](sealed-secrets.md#back-up-and-restore-the-key-registry) first.

### 2. Delete the cluster and Colima

**There is no undo after this step.** Type `DELETE project2027 AND LOSE DATA`
when asked.

```sh
make cluster-delete
lab_docker ps -a
```

Expect no containers in the list. Keep the VM running and delete it with the
next command. Answer `y` to both questions.

```sh
colima delete --profile project2027 --data
```

`--data` also removes the container disk. Colima only cleans up its Docker
context while the VM is running, so do not run `make down` first.

Move the old cluster login aside and check that nothing is left.

```sh
mv "$HOME/.kube/project2027.yaml" "$HOME/.kube/project2027.yaml.old-$(date +%Y%m%d%H%M%S)"
colima list
docker context ls
```

Expect no `project2027` in either list. Everything is now shut down. You can
stop here and rebuild another day.

### 3. Create Colima and the cluster

```sh
make preflight && make up && make status
lab config current-context
lab_docker exec k3d-project2027-server-0 ip -4 addr show flannel.1
```

Expect three Ready nodes, `k3d-project2027` and the address `10.42.0.0/32`.
For a different address stop and read the
[network rule](sealed-secrets.md#bootstrap-the-controller).

### 4. Install Argo CD and Nginx

```sh
make argocd-install
tlsdir="$HOME/.config/project2027/argocd"
argo create secret tls argocd-server-tls \
  --cert="$tlsdir/argocd.localhost.crt" --key="$tlsdir/argocd.localhost.key"
lab apply -f environments/local/platform-lab/namespace.yaml
lab apply -f environments/local/platform-lab/
argo apply -f environments/local/projects/lab.yaml -f environments/local/applications/nginx.yaml
app_ready nginx
make argocd-verify
```

Expect Nginx to be Synced and Healthy.

### 5. Restore the sealing keys

Install the definitions and permissions first.

```sh
make -s monitoring-crds | lab apply --server-side --field-manager=project2027-crds -f -
make -s sealed-secrets-crd | lab apply --server-side --field-manager=project2027-crds -f -
lab wait --for=condition=Established crd --all --timeout=90s
lab apply -f environments/local/monitoring/namespace.yaml -f environments/local/monitoring/access.yaml
lab apply -f environments/local/sealed-secrets/namespace.yaml -f environments/local/sealed-secrets/access.yaml
argo apply -f environments/local/projects/sealed-secrets.yaml
```

Restore the keys **before** the controller starts. macOS asks for the image
password. It is in Keychain Access under the image file name.

```sh
image=$(ls ~/.config/project2027/backups/sealed-secrets-backup-*.dmg | sort | tail -n 1)
mnt=$(cd "$(mktemp -d)" && pwd -P)
hdiutil attach -readonly -nobrowse -owners on -mountpoint "$mnt" "$image"
sealed create -f "$mnt/keys.json" -o name
hdiutil detach "$mnt"
```

Expect one or more key names. Start the controller and test the keys.

```sh
argo apply -f environments/local/applications/sealed-secrets.yaml
app_ready sealed-secrets
kubeseal --kubeconfig="$KUBECONFIG" --context=k3d-project2027 \
  --controller-namespace=sealed-secrets --controller-name=sealed-secrets \
  --validate < observability/prometheus/resources/metrics-auth.yaml && echo "Keys work"
```

Do not continue until you see `Keys work`.

### 6. Restore the certificates

```sh
lab apply --server-side -f environments/local/cert-manager/namespace.yaml
make -s cert-manager-bootstrap | lab apply --server-side -f -
lab wait --for=condition=Established crd --all --timeout=90s
lab apply --server-side -f environments/local/cert-manager/admission.yaml -f environments/local/cert-manager/access.yaml
argo apply -f environments/local/projects/cert-manager.yaml
sync_app cert-manager
app_ready cert-manager
.local/cmctl check api --wait=2m
```

Expect `The cert-manager API is ready`. Restore your original certificate authority. Never run `make ca-create` here.

```sh
make ca-restore CONFIRM=project2027
lab apply --server-side -f environments/local/cert-manager/issuer.yaml
lab wait --for=condition=Ready clusterissuer/project2027 --timeout=90s
argo apply -f environments/local/projects/lab-certificates.yaml
sync_app lab-certificates
app_ready lab-certificates
make certificate-status
```

Expect four Ready certificates.

### 7. Start monitoring

```sh
make monitoring-init
argo apply -f environments/local/projects/monitoring.yaml -f environments/local/applications/monitoring.yaml
app_ready monitoring
make verify-https
make sealed-secrets-status
```

`monitoring-init` reuses your saved passwords. Grafana starts with an empty
database and loads its dashboards from Git.

### 8. Start logging and tracing

Loki must be ready before Alloy sends logs to it. Traefik tracing goes last.

```sh
lab apply -f environments/local/logging/namespace.yaml -f environments/local/logging/network.yaml -f environments/local/logging/access.yaml
make logging-init
argo apply -f environments/local/projects/logging.yaml -f environments/local/applications/loki.yaml
app_ready loki
logging rollout status sts/loki --timeout=5m
argo apply -f environments/local/applications/alloy.yaml
app_ready alloy
argo apply -f environments/local/projects/tempo.yaml -f environments/local/applications/tempo.yaml
app_ready tempo
lab apply -f environments/local/traefik.yaml
lab -n kube-system rollout status deploy/traefik --timeout=5m
```

### 9. Check everything and back up

Wait a few minutes. The first command sends one request so there is a trace to find.

```sh
curl --noproxy '*' --resolve nginx.lab.test:8080:127.0.0.1 -fsS -o /dev/null -w '%{http_code}\n' http://nginx.lab.test:8080/
make status
argo get applications
make credentials-status
make monitoring-targets
make logging-status
make tracing-status
```

Expect `200`, eight Synced and Healthy Applications and 30 targets. A warning
about the initial Argo CD password is normal until you change it. Then save a
backup of the new cluster.

```sh
make backup-status && make backup && make restore-test
```

### 10. Turn security monitoring back on

Skip this if you did not use the Falco pilot. It restarts the K3s server once.

```sh
make audit-enable CONFIRM=project2027
make status
make audit-status
sync_app security-events
app_ready security-events
make security-status
```

Expect nine Applications and 32 targets.

## Sign in after a rebuild

Run `make urls` to see every address and whether it is ready.

| Site | User | Password |
| --- | --- | --- |
| [Argo CD](https://argocd.localhost:8443) | `admin` | **New.** Copy it with the command below, then [change it](argocd.md#sign-in). |
| [Grafana](https://grafana.localhost:8443) | `admin` | `pbcopy < ~/.config/project2027/monitoring/grafana` |
| [Prometheus](https://prometheus.localhost:8443) and [Alertmanager](https://alertmanager.localhost:8443) | `observer` | `pbcopy < ~/.config/project2027/monitoring/metrics` |

```sh
argo get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -D | pbcopy
```

Clear the clipboard afterwards with `pbcopy < /dev/null`.

## If something goes wrong

After fixing a problem, run the same block again. `AlreadyExists` for a Secret
you created a moment ago is safe to ignore. Never delete a Secret to get past it.

| Message or symptom | What to do |
| --- | --- |
| `Context colima-project2027 already exists without a matching VM` | Run `docker context rm colima-project2027`, then repeat step 3. |
| `k3d-project2027 already exists but this engine has no cluster` | The old login file is still there. Repeat the `mv` command in step 2. |
| `TCP 8443 is in use on the Mac` | Run `colima list` and `docker ps`. Stop whatever else uses the port. |
| `Readiness timed out` | Images may still be downloading. Run `make status` again. See [K3d symptoms](k3d.md#other-symptoms). |
| `app_ready` times out | Run `argo describe application NAME` and read the conditions at the end. |
| The `kubeseal` check fails | Stop before step 7. Follow [key recovery](sealed-secrets.md#recover-sealing-keys). |
| `Requires confirmation and an absent CA Secret` | Either `CONFIRM=project2027` is missing or the CA is already restored. Check with `lab -n cert-manager get secret project2027-ca`. |
| Argo CD shows a certificate warning | Wait a minute and run `make verify-https`. See [TLS diagnosis](tls.md#diagnosis). |

For the reasons behind each step read [Argo CD](argocd.md),
[Sealed Secrets](sealed-secrets.md), [TLS](tls.md), [monitoring](monitoring.md),
[logging](logging.md), [tracing](tracing.md) and [security events](security-events.md).
Those runbooks register each Application paused so you can review it first.
This guide skips the pause because it installs the already reviewed `main`
on an empty cluster.
