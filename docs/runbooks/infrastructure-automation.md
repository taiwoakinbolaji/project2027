# Operate the local lab with Make

Use the [setup guide](infrastructure-setup.md) for installation, inventory
and choosing the client file. Start with `make help` in the checkout root.
The [automation decision](../decisions/0003-infrastructure-automation.md)
explains why these targets wrap the native tools.

## Target reference

Each row is a separate example. Read the prerequisites before running a
state-changing target. `make` with no arguments prints help. Make serialises
targets within one invocation. Avoid concurrent lifecycle commands in other
terminals. Stop at any unexpected result.

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make help` | Make prints the target list using `printf`. | No dependencies beyond Make and Bash are checked. |
| `make doctor` | Reports tool versions, runs `yamllint` and `k3d config migrate` into scratch space, then inspects configuration, ownership and relevant ports. | Preflight succeeds for a clean, unprovisioned machine or a consistent environment. A stopped VM limits inspection. Repeat after VM startup. |
| `make infra-up` | For a new profile, `mkdir` and `cp -n` initialise the YAML. If inactive, run `colima start --profile project2027 --activate=false --save-config=false`. | The dedicated VM runs and Docker answers on its verified socket. Existing files are retained. No cluster creation. |
| `make cluster-create` | On the running VM, use `k3d cluster create --config infrastructure/local/k3d-config.yaml` only when absent. Otherwise follow the start or running path. | One server, two agents, registered access and passing health checks. |
| `make cluster-start` | For an existing stopped cluster, run `k3d cluster start project2027 --wait --timeout 5m`. | Resumes or verifies the existing cluster, repairs access and waits for health. Missing cluster fails. |
| `make kubeconfig` | On a running dedicated cluster, stage a `k3d kubeconfig merge` and verify the result as described below. | Adds or refreshes the project entry without switching an unrelated selection. No cluster restart. |
| `make status` | Read the VM, Docker and K3d inventory, then query the API, nodes, system pods and storage. | Prints health immediately. Missing or unhealthy layers produce a nonzero exit. No automatic repair. |
| `make cluster-stop` | Run `k3d cluster stop project2027` and recheck inventory. | Cluster retained, VM still available. Already stopped or absent is a no-op. |
| `make infra-down` | Check running containers, stop the cluster, verify no containers remain running, then `colima stop --profile project2027`. | Dedicated VM reports stopped. A failed cluster stop or another running workload blocks VM shutdown. |
| `make up` | Ensure the VM, then run the same logic as `cluster-create`. | A healthy cluster or a diagnostic at the failed step. Repeated runs reuse running resources. |
| `make down` | Same ordered shutdown as `infra-down`. | Releases VM resources without deleting the cluster. Repeating is safe. |
| `make install-helm` | [Install or upgrade the shared Helm CLI](../../README.md#install-and-validate) explicitly. | `helm version --short` reports the pinned version. No Kubernetes operations. |
| `make ci` | Run [YAML and Kubernetes validation](../../README.md#continuous-integration), including `make validate-helm`. | Both checks pass using the pinned schema source. |
| `make render-helm` | Preview [application packages](../../README.md#helm-packaging) locally. | YAML on stdout when present. An empty application directory reports a skip. |
| `make validate` | Run `make ci` followed by `/bin/bash scripts/validate.sh`. | Static checks, mock tests, Git checks and hooks pass without a live cluster. Formatting hooks can edit working files. |
| `make cluster-delete` | Only after [backup and confirmation](k3d.md#backup-and-rebuild), run `k3d cluster delete project2027` with an isolated kubeconfig. | Dedicated cluster disappears. User kubeconfigs remain. Data may be permanently lost. |

The [Makefile](../../Makefile) delegates lifecycle commands to
[infra.sh](../../scripts/infra.sh). From another directory, use
`make -C "$repo" status` with `repo` set to the absolute checkout path.
The dispatcher resolves its files from its own location. Successful
commands return zero. GNU Make normally returns 2 on recipe failure.
Read the first diagnostic above Make's error.

## What the automation checks

1. [Common settings](../../scripts/common.sh) parse both YAML files with
   Ruby safe loading and jq. The cluster name, loopback mappings, pinned
   image, topology and readiness options are checked before lifecycle actions.
2. [Colima checks](../../scripts/colima.sh) compare managed settings, clear
   inherited endpoint overrides in the dispatcher and [verify the socket](colima.md#verify-docker-connectivity).
   Docker and K3d run against the discovered `DOCKER_HOST` in that process.
   Other engines are outside its inventory. A stopped VM can hide a cluster.
3. [Cluster checks](../../scripts/cluster.sh) inspect the named cluster on
   that daemon. Creation checks for retained containers, networks, volumes
   and client entries. Creation and resume check host and VM ports. A running
   cluster must publish the exact API and ingress bindings from YAML before
   the scripts use Kubernetes credentials. Changing the YAML does not upgrade
   an existing image or reconcile every cluster setting.
4. [Client management](../../scripts/kubernetes.sh) uses one explicit file
   and context. K3d's implicit writes go to temporary storage. Registration
   stages a merge beside the destination and verifies the URL, TLS setting,
   unrelated entries and current selection. An unchanged file needs no write.
   Before replacement, an existing file receives a private sibling backup.
   Files are installed with mode 0600. See [client recovery](k3d.md#missing-kubernetes-context).
5. K3d's startup timeout and the subsequent health loop each use the YAML
   wait budget. The loop polls every three seconds with five-second kubectl
   request timeouts. A final poll can extend past the deadline. It checks
   `/livez`, `/readyz`, the Ready count and active node pressure. It
   requires available replicas for the four [packaged Deployments](../architecture/kubernetes-cluster.md#packaged-services-and-storage),
   Traefik ServiceLB coverage on every node, healthy system pods (including
   successful jobs) and `local-path`. If the packaged stack changes, review
   these expectations and the mock tests together. Use the [full probes](k3d.md#verify-readiness-and-ingress)
   for networking and [metrics](k3d.md#inspect-node-resources-and-metrics)
   for capacity. Historical warnings and usage fluctuations do not fail status.

## Diagnose a failed target

| Symptom | Action and verification |
| --- | --- |
| Missing tool or unsupported flag | Compare `make doctor` with the [tested tools](infrastructure-setup.md#1-install-tools-and-clone). Activate the hook environment, then retry. |
| Missing VM or conflicting settings | Review [Colima drift](colima.md#configuration-drift) and check the profile home. After correction rerun `make doctor`. |
| Wrong engine or occupied ports | Check [ownership](k3d.md#wrong-engine-or-duplicate-cluster). Repeat inventory and socket checks before any change. |
| K3d timeout or partial cluster | Inspect [node and pod diagnostics](k3d.md#other-symptoms). Check VM capacity and rerun `make status`. |
| Missing context or certificate failure | Confirm the file and endpoint before [repairing access](k3d.md#missing-kubernetes-context). Expect `ok` from the readiness endpoint. |
| Shutdown refused | Run `docker --context colima-project2027 ps`. Identify other workloads or a partial stop and resolve with their owner before retrying. |
| Validation failure | Use `shfmt -ln bash -i 2 -ci -d scripts/*.sh tests/*.sh` for formatting differences or `/bin/bash tests/lifecycle.sh` to isolate tests. Review [hook diagnostics](../git-workflow.md#diagnose-a-failed-check). Rerun `make validate`. |

## Validation scope

After CI checks, `make validate` runs Bash syntax checks, ShellCheck, shfmt
in diff mode, YAML safety checks and K3d schema migration to a temporary file.
It then runs [simulations](../../tests/lifecycle.sh), Git whitespace checks
and [pinned hooks](../../.pre-commit-config.yaml) over tracked and nonignored
new files. Gitleaks in the hook examines staged changes. See [working tree
scanning](../../README.md#local-validation) for untracked files.

On 30 December 2026 the repository contained no application charts.
An isolated copy of the bundled Traefik chart passed Helm 4.3.3 lint
and strict validation of six rendered resources. The separate Traefik CRD
package used a v1 chart with a v2-only type field. The Gateway API CRD
package required a CustomResourceDefinition schema missing from the
pinned registry. Neither belongs to the application pipeline. For future
packages, resolve lint issues and pin any additional schemas explicitly.
No Helm install, upgrade or rollback was exercised against the cluster.

The simulations substitute [command doubles](../../tests/mock.sh) in a
temporary home. Only the local kubectl parser reads fixture credentials.
They require permission to create a temporary Unix socket. Live checks
covered the initial ownership conflict, creation, registration in a fresh
client file, repeated startup, shutdown, stopped status and resume.
The old cluster was retired with a separate source-only K3d command.
Credential replacement and the dedicated `make cluster-delete` target
were exercised only in simulation.
