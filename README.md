# project2027

A Kubernetes home lab for practising repeatable provisioning, troubleshooting
and recovery on a 16 GB Apple Silicon Mac. The [Colima VM](docs/architecture/local-infrastructure.md)
runs Docker. [K3d](docs/architecture/kubernetes-cluster.md) runs a K3s server
and two agents on that single host. Both definitions live in
[infrastructure/local](infrastructure/local/).

## Quick start

**New checkout?** Use the [setup guide](docs/runbooks/infrastructure-setup.md)
for installation, Docker ownership checks and first provisioning.

**Existing lab?** From the repository root, select the private client file
in each new lab terminal. Run `make help` for everyday commands.

```sh
export KUBECONFIG="$HOME/.kube/project2027.yaml"
source scripts/lab-shell.sh
make help
```

The [shared helpers](scripts/lab-shell.sh) are the short commands every runbook
uses: `lab` for the cluster, `argo`, `mon`, `logging`, `sealed` and `workload`
for one namespace each, and `lab_docker` for the Colima engine.

### Everyday commands

Choose the command for your task. Use `make help-all` for targeted CI
checks, Helm previews, advanced operations and recovery.

| Command | When to use it |
| --- | --- |
| `make preflight` | Check tools, configuration and ownership before starting the lab. |
| `make up` | Start the lab when you also authorise creating missing resources. For [resume only](docs/runbooks/infrastructure-setup.md#returning-to-a-known-cluster), use the retained cluster procedure. |
| `make status` | Inspect a running lab without repairing or restarting it. |
| `make urls` | Show every service address, its login name and whether it answers. Run it after `make up`. |
| `make backup` | After [approved setup](docs/runbooks/disaster-recovery.md#first-setup), capture K3s and Grafana online with matching recovery credentials. |
| `make validate` | Run the full repository checks before committing. No running cluster is needed. Review any formatter edits. |
| `make down` | Stop the cluster and its VM when finished. The cluster is retained. |

For a healthy `make status`, expect Docker engine `colima-project2027`,
context `k3d-project2027`, three Ready nodes, healthy system pods and
local storage. Make uses the dedicated
file by default. The export also selects it for kubectl and Helm. The API
listens on `127.0.0.1:6445` and ingress uses ports 8080 and 8443 on loopback.

### Open the lab

Complete the [dashboard](docs/runbooks/argocd.md#local-dashboard-and-repository-access)
and [HTTPS](docs/runbooks/tls.md) setup once before signing in. Run `make urls`
to list the addresses configured on your running lab.

| Local URL | Use it for |
| --- | --- |
| [Argo CD](https://argocd.localhost:8443) | Delivery status and sync history |
| [Grafana](https://grafana.localhost:8443/d/project2027-platform) | Dashboards, logs and traces |
| [Prometheus](https://prometheus.localhost:8443/) and [Alertmanager](https://alertmanager.localhost:8443/) | Queries, targets and alert state |

## How the parts fit together

Each component keeps its settings, operator-applied setup and delivery
policy in separate places because different identities own them. Start with
the row for the component you want to change. The linked name opens its runbook.

| Component | Namespace | Delivery | Settings | Applied by the operator | Check |
| --- | --- | --- | --- | --- | --- |
| [Argo CD](docs/runbooks/argocd.md) | argocd | Helm, by the operator | [bootstrap/argocd](bootstrap/argocd/) | [Namespace](environments/local/argocd/) | `make argocd-status` |
| [Nginx](docs/runbooks/argocd.md#verify-auto-sync) | platform-lab | [Auto-sync](environments/local/applications/nginx.yaml) | [applications/nginx](applications/nginx/) | [Namespace and quota](environments/local/platform-lab/), [access](environments/local/platform-lab/access.yaml) | `make argocd-verify` |
| [Prometheus, Alertmanager and Grafana](docs/runbooks/monitoring.md) | monitoring | [Auto-sync](environments/local/applications/monitoring.yaml) | [Prometheus](observability/prometheus/), [Grafana](observability/grafana/) | [Namespace and access](environments/local/monitoring/) | `make monitoring-status` |
| [Loki and Alloy](docs/runbooks/logging.md) | logging | Auto-sync, [Loki](environments/local/applications/loki.yaml) then [Alloy](environments/local/applications/alloy.yaml) | [Loki](observability/loki/), [Alloy](observability/alloy/) | [Namespace, access and network](environments/local/logging/) | `make logging-status` |
| [Tempo](docs/runbooks/tracing.md) | monitoring | [Auto-sync](environments/local/applications/tempo.yaml) | [observability/tempo](observability/tempo/) | [Monitoring access](environments/local/monitoring/) | `make tracing-status` |
| [Falco pilot and audit reader](docs/runbooks/security-events.md) | logging | [Manual sync](environments/local/applications/security-events.yaml) | [observability/security](observability/security/) | [K3s audit policy](platform/audit/) | `make security-status` |
| [Sealed Secrets](docs/runbooks/sealed-secrets.md) | sealed-secrets | [Auto-sync](environments/local/applications/sealed-secrets.yaml) | [platform/sealed-secrets](platform/sealed-secrets/) | [Namespace and access](environments/local/sealed-secrets/) | `make sealed-secrets-status` |
| [cert-manager](docs/runbooks/tls.md) | cert-manager | [Manual sync](environments/local/applications/cert-manager.yaml) | [platform/cert-manager](platform/cert-manager/) | [Namespace, access and issuer](environments/local/cert-manager/) | `make certificate-status` |
| [HTTPS certificates](docs/runbooks/tls.md#bootstrap-and-sync) | monitoring, argocd | [Manual sync](environments/local/applications/lab-certificates.yaml) | [Certificates](environments/local/cert-manager/certificates/) | Issuer above | `make verify-https` |
| [Traefik](docs/runbooks/tracing.md) | kube-system | K3s | [traefik.yaml](environments/local/traefik.yaml) | The same file | `make status` |

[AppProjects](environments/local/projects/) limit what each Application may
deploy. Paths in the Settings column are read live by Argo CD unless the
Delivery column says otherwise. Plan a reviewed handover before moving them.

## Guides

**Operate the lab.** Follow these [runbooks](docs/runbooks/) against the running platform.

| Task | Runbooks |
| --- | --- |
| Build and run | [Setup](docs/runbooks/infrastructure-setup.md), [shut down and rebuild](docs/runbooks/shutdown-and-rebuild.md), [Make targets](docs/runbooks/infrastructure-automation.md), [Colima](docs/runbooks/colima.md), [K3d](docs/runbooks/k3d.md) |
| Deliver changes | [Argo CD](docs/runbooks/argocd.md), [Helm](docs/runbooks/helm.md), [one-time migrations](docs/runbooks/migrations.md) |
| Observe | [Monitoring](docs/runbooks/monitoring.md), [logging](docs/runbooks/logging.md), [tracing](docs/runbooks/tracing.md), [SLOs, alerts and incidents](docs/runbooks/reliability.md) |
| Secure | [Platform security](docs/runbooks/platform-security.md), [Sealed Secrets](docs/runbooks/sealed-secrets.md), [TLS](docs/runbooks/tls.md), [image scanning](docs/runbooks/vulnerability-management.md), [security events](docs/runbooks/security-events.md) |
| Recover | [Backup and disaster recovery](docs/runbooks/disaster-recovery.md) |

**Learn Kubernetes.** These [labs](docs/labs/) use disposable or dedicated objects.

| Lab | Practise |
| --- | --- |
| [Workloads](docs/labs/workload-basics.md) | Services, ingress, DNS, quotas, scheduling and rollouts |
| [Storage](docs/labs/storage-basics.md) | Node-local volumes, StatefulSet replacement and file restore |
| [Security](docs/labs/security-basics.md) | Pod readers, Pod Security Standards and traffic isolation |

**Understand the design.** Read the [cluster](docs/architecture/kubernetes-cluster.md)
and [host](docs/architecture/local-infrastructure.md) architecture, the
[decisions](docs/decisions/README.md) and the dated [test records](docs/records/).

**Contribute.** Follow the [engineering standards](AGENTS.md) and the
[Git workflow](docs/git-workflow.md), which covers local validation and CI.

## Status and planned work

Provisioning, GitOps delivery, observability, HTTPS, encrypted credentials,
encrypted backups and security checks run on one Mac. CI checks the same
inputs without cluster access. An isolated database restore was tested. A
full rebuild from backup and external alert delivery were not.

1. Approve independent backup storage and rehearse recovery on an isolated replacement.
2. Connect approved notification destinations and test restoring data after a rebuild.
3. Evaluate reusable components on AWS EKS with Terraform. Keep cloud
   identity, networking and cost decisions separate from the local lab.

## Directory responsibilities

Create a directory with its first real file. `infrastructure/aws/` is the
only reserved placeholder, for the [planned](#status-and-planned-work) EKS evaluation.

| Path | Responsibility |
| --- | --- |
| `infrastructure/local/` | Define the Colima Docker host and local K3d cluster, and record the system images it runs. |
| `infrastructure/aws/` | Reserved for AWS infrastructure for EKS with Terraform. |
| `bootstrap/` | Install the minimum components needed to start GitOps on a new cluster. |
| [`environments/local/`](environments/local/) | Hold what the operator applies to the local cluster. Each namespace has one folder for its policy, access and network rules. `projects/` and `applications/` register them with Argo CD. |
| `platform/` | Configure shared services: cert-manager, Sealed Secrets and K3s API auditing. |
| `observability/` | Configure metrics, logs, traces, discovery, traffic policy and TLS routes. |
| `applications/` | Package workloads with Kustomize or [Helm](docs/runbooks/helm.md), including their Service and Ingress. |
| `scripts/` | Automate repeatable setup, inspection and maintenance tasks. See [which script does what](docs/runbooks/infrastructure-automation.md#find-the-script-behind-a-target). |
| `scripts/validate/` | Check charts, manifests and rules offline, one file per component. |
| `tests/` | Simulate infrastructure operations offline and keep manual Kubernetes exercises separate from platform services. |
| `docs/architecture/` | Explain system boundaries, dependencies and data flows. |
| `docs/decisions/` | Record significant choices, alternatives and trade-offs. |
| `docs/labs/` | Teach Kubernetes concepts with manual exercises. |
| `docs/records/` | Keep dated measurements and test evidence out of the procedures. |
| `docs/runbooks/` | Give operators tested steps for routine tasks, troubleshooting and recovery. |
| `.github/workflows/` | Define GitHub Actions checks for proposed changes. |
