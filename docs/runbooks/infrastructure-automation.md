# Operate the local lab with Make

Use the [setup guide](infrastructure-setup.md) for installation, inventory
and choosing the client file. Start with `make help` in the checkout root.
Use `make preflight` to check the machine before operating the lab.
Use `make validate` to check a repository change, even when the VM is off.
Run `make help-all` to find individual checks or recovery commands.
The [automation decision](../decisions/0003-infrastructure-automation.md)
explains why these targets wrap the native tools.

## Target reference

Each row is a separate example. Read the prerequisites before running a
state-changing target. `make` with no arguments prints help. Make serialises
targets within one invocation. Avoid concurrent lifecycle commands in other
terminals. Stop at any unexpected result.

### Getting started

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make help` | Show the short list of setup, daily and validation commands. | Same output as plain `make`. |
| `make help-all` | Extend the short list with targeted checks, previews, advanced operations and a separate destructive section. | Only prints help. Neither help target contacts the lab. |
| `make preflight` | Check the pinned Helm version, report tools, lint infrastructure YAML, parse the K3d config in scratch space and inspect ownership and ports. | A clean Mac with prerequisites or a consistent lab passes. Repeat after VM startup for engine checks. |
| `make install-helm` | [Install or upgrade the shared Helm CLI](../../README.md#install-and-validate) explicitly. | `helm version --short` reports the pinned version. No Kubernetes operations. |

### Daily operations

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make up` | Ensure the VM, then run the same logic as `cluster-create`. | A healthy cluster or a diagnostic at the failed step. Repeated runs reuse running resources. |
| `make status` | Read the VM, Docker and K3d inventory, then query the API, nodes, system pods and storage. | Prints health immediately. Missing or unhealthy layers produce a nonzero exit. No automatic repair. |
| `make down` | Check running containers, stop the cluster, verify no containers remain running, then `colima stop --profile project2027`. | Dedicated VM reports stopped. A failed cluster stop or another running workload blocks VM shutdown. |

### Validation

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make validate` | Run `make ci` followed by the [local checks](#validation-scope). | Expect `Validation complete.` without a running lab. Review any formatting edits. |

### Targeted checks and previews

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make ci` | Lint YAML and run the complete security and manifest suite. | Same [checks as GitHub Actions](../../README.md#continuous-integration) with local tools. |
| `make install-trivy` | Verify the checkout-local executable or install from a pinned archive. | [Verified version and provenance](security-basics.md#vulnerability-management). |
| `make validate-security` | Run manifest validation once and scan sources, rendered resources and ARM64 images. | [Gate and reports](security-basics.md#security-gate-and-reports). |
| `make image-inventory` | Inspect the dedicated live lab through the verified client and Docker context. | [Compare observed identities](security-basics.md#compare-live-and-declared-images). |
| `make validate-logging` | Validate Loki, Alloy, Tempo and Traefik telemetry. | All three native configuration checks pass. |
| `make tracing-status` | Check GitOps, Tempo, endpoints and a recent TraceQL match. | Fails for a missing Application, incomplete OTLP endpoints or no recent matches. [Verify tracing](monitoring.md#verify-tracing) with real traffic. |
| `make validate-monitoring` | Render the stack with both values files and build the monitoring Kustomization. Check schemas, permissions, [dashboards](monitoring.md#provision-verify-and-recover), rules and routes. | Values match the Application order. Rule fixtures and [receiver checks](monitoring.md#alerting) pass without cluster access. |
| `make validate-yaml` | Lint repository YAML with the [shared rules](../../.yamllint.yaml). | No errors. Unrendered templates are excluded. |
| `make validate-kubernetes` | Render Kustomize directories and check those resources and standalone manifests. | Strict Kubeconform summaries show zero errors, invalid or skipped resources. |
| `make validate-helm` | Verify Helm, check dependency pins and locks, lint and render charts, then check their schemas. | All charts pass. Kustomize packages and folders containing only `.gitkeep` are skipped. |
| `make validate-argocd` | Verify the archive, lint the chart, check rendered dashboard routing and extract the two Argo CD CRD schemas. | The TLS route, GitOps policies, custom resources and namespace access pass without cluster access. |
| `make render-helm` | Preview [Helm packages](../../README.md#helm-packaging) locally. Add `APP=name` to select one chart. For Nginx run `kubectl kustomize applications/nginx`. | YAML on stdout when present. Unknown names fail. Keep output private. |

### GitOps

See the [Argo CD runbook](argocd.md) for ownership checks and Nginx auto-sync.
For routine access open [the HTTPS dashboard](https://argocd.localhost:8443)
after [certificate setup](argocd.md#local-dashboard-and-repository-access).
These targets always use the dedicated client, even if the shell selects a different file.

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make argocd-install` | Bootstrap the verified Helm chart. | Install once or reuse the deployed release. No workload sync. |
| `make argocd-upgrade` | Apply reviewed chart and values changes through Helm. | A new release revision after a successful upgrade. |
| `make argocd-status` | Inspect release, rollouts, projects and applications. | Four active components Ready. Check sync and health columns separately. |
| `make argocd-diff` | Compare Nginx at the SHA evaluated by Argo CD with live objects via dry runs. | No changes. For a diff, review live minus lines and proposed plus lines. Fetch main if the SHA is missing. |
| `make argocd-verify` | Check sync, health, inventory and rollout. Optionally pass `REVISION=full-SHA`. | Exit zero for a converged snapshot at the requested comparison revision. Inspect the policy separately during a pause. |
| `make argocd-diagnose` | Show current policy, operation, conditions, resources, endpoints and Deployment events. | Two Ready pods and two endpoints. Review failures in the [runbook](argocd.md#upgrade-and-troubleshoot). |
| `make argocd-dashboard` | Bypass Traefik for troubleshooting with a temporary forward. | Open `https://argocd.localhost:9090` until Ctrl-C. Override with `ARGOCD_PORT`. |

### Advanced operations

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make infra-up` | For a new profile, `mkdir` and `cp -n` initialise the YAML. If inactive, run `colima start --profile project2027 --activate=false --save-config=false`. | The dedicated VM runs and Docker answers on its verified socket. Existing files are retained. No cluster creation. |
| `make cluster-create` | On the running VM, use `k3d cluster create --config infrastructure/local/k3d-config.yaml` only when absent. Otherwise follow the start or running path. | One server, two agents, registered access and passing health checks. |
| `make cluster-start` | For an existing stopped cluster, run `k3d cluster start project2027 --wait --timeout 5m`. | Resumes or verifies the existing cluster, repairs access and waits for health. Missing cluster fails. |
| `make cluster-stop` | Run `k3d cluster stop project2027` and recheck inventory. | Cluster retained, VM still available. Already stopped or absent is a no-op. |
| `make kubeconfig` | On a running dedicated cluster, stage a `k3d kubeconfig merge` and verify the result as described below. | Adds or refreshes the project entry without switching an unrelated selection. No cluster restart. |
| `make monitoring-diagnose` | Inspect discovery, namespace events, recent cluster warnings and affected containers. | Compare warning timestamps and last exits with current readiness in [incident response](monitoring.md#incident-response). |
| `make monitoring-reset-grafana` | Rotate the original lab administrator password after explicit confirmation. | Follow [Grafana recovery](monitoring.md#recover-grafana-access) and verify all provisioned data sources. |

### Destructive operations

| Example | Underlying operation | Expected result |
| --- | --- | --- |
| `make cluster-delete` | Only after [backup and confirmation](k3d.md#backup-and-rebuild), run `k3d cluster delete project2027` with an isolated kubeconfig. | Dedicated cluster disappears. User kubeconfigs remain. Data may be permanently lost. |

## How Make runs commands

Older instructions may use `make doctor`. This temporary alias runs
`make preflight` with the same checks. Use the new name in scripts.

The [Makefile](../../Makefile) sends lifecycle commands to
[infra.sh](../../scripts/infra.sh). From another directory, use
`make -C "$repo" status` with `repo` set to the absolute checkout path.
The dispatcher resolves its files from its own location. Successful
commands return zero. GNU Make normally returns 2 on recipe failure.
Read the first diagnostic above Make's error.

## What the automation checks

To trace `make up` without starting anything, run `make -n up` at the
repository root. Expect `/bin/bash scripts/infra.sh up`. Make prints the
entry point. Open [`main()`](../../scripts/infra.sh) and follow
`ensure_profile`, `inspect_cluster` and `ensure_cluster` through the modules below.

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
4. [Kubernetes access and health checks](../../scripts/kubernetes-runtime.sh) use one explicit file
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
| Missing tool or unsupported flag | Compare `make preflight` with the [tested tools](infrastructure-setup.md#1-install-tools-and-clone). Activate the hook environment, then retry. |
| Helm missing or wrong version | Check `type -a helm`, follow [Helm setup](../../README.md#install-and-validate), then rerun `make preflight`. |
| Missing VM or conflicting settings | Review [Colima drift](colima.md#configuration-drift) and check the profile home. After correction rerun `make preflight`. |
| Wrong engine or occupied ports | Check [ownership](k3d.md#wrong-engine-or-duplicate-cluster). Repeat inventory and socket checks before any change. |
| K3d timeout or partial cluster | Inspect [node and pod diagnostics](k3d.md#other-symptoms). Check VM capacity and rerun `make status`. |
| Missing context or certificate failure | Confirm the file and endpoint before [repairing access](k3d.md#missing-kubernetes-context). Expect `ok` from the readiness endpoint. |
| Shutdown refused | Run `docker --context colima-project2027 ps`. Identify other workloads or a partial stop and resolve with their owner before retrying. |
| Validation failure | Use `shfmt -ln bash -i 2 -ci -d scripts/*.sh tests/*.sh` for formatting differences or `/bin/bash tests/lifecycle.sh` to isolate tests. Review [hook diagnostics](../git-workflow.md#diagnose-a-failed-check). Rerun `make validate`. |

## Validation scope

The [manifest validator](../../scripts/validate-manifests.sh) shares one
Kubernetes version and strict schema policy across Kustomize, plain YAML
and rendered charts. Applications use either `kustomization.yaml` or
`Chart.yaml`. Kubernetes validation covers the local namespace manifests and
checks Nginx renders only its three application objects. Both Helm targets use the same rendering function.
The [Helm CLI script](../../scripts/helm-cli.sh) checks the version for
preflight and chart operations. Only `make install-helm` selects installation.

After CI checks, `make validate` calls the [repository validator](../../scripts/validate-repository.sh)
for Bash syntax checks, ShellCheck, shfmt
in diff mode, YAML safety checks and K3d schema migration to a temporary file.
It then runs [simulations](../../tests/lifecycle.sh), Git whitespace checks
and [pinned hooks](../../.pre-commit-config.yaml) over tracked and nonignored
new files. Make skips the second Yamllint pass only during this run.
The separate YAML parser still runs. Gitleaks in the hook examines staged changes. See [working tree
scanning](../../README.md#local-validation) for untracked files.

The consolidated validator was checked without a cluster using an isolated
copy of the network client manifest to exercise chart lint, local overrides,
application selection and strict rendering checks. No chart was added.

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

The [monitoring runbook](monitoring.md) covers `make monitoring-*`, `make logging-init`, `make logging-status` and `make tracing-status`.
`make ci` also runs `make validate-monitoring` with the pinned upstream chart,
matching Operator and Traefik schemas and checksum-verified promtool.
