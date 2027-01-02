# Start with docs/runbooks/infrastructure-setup.md for a fresh Mac.
SHELL := /bin/bash
# Keep lifecycle operations sequential within a single Make invocation.
.NOTPARALLEL:

# Part 1 describes every command. Part 2 shows which script runs it.
# "make help-all" prints each "##@ Section" and "target: ## text" line below.
# "make help" prints only the sections marked with *. Each described target
# is also phony, so a new command needs one line here and its recipe.
HASH := \#
.PHONY: $(shell sed -n 's/^\([a-z][a-z-]*\):.*$(HASH)$(HASH) .*/\1/p' Makefile)

##@ Getting started *
preflight: ## Check tools, configuration and target ownership
install-helm: ## Install or upgrade the shared Helm CLI

##@ Daily operations *
up: ## Start the lab, creating missing resources
status: ## Check VM, Docker, cluster, API, nodes, pods and storage
urls: ## Show the URL, login name and state of every service
backup: ## Capture an encrypted recovery set
down: ## Stop the cluster and VM, retaining data

##@ Validation *
validate: ci ## Run all repository checks before committing

##@ Help *
help: ## Show the everyday commands
help-all: ## Show all commands, including recovery and targeted checks

##@ Targeted checks and previews (no cluster needed)
ci: check-secrets validate-docs validate-yaml validate-security ## Run just the GitHub Actions checks locally
check-secrets: ## Reject plain Secrets and unreviewed grants in tracked and new files
validate-docs: ## Check documentation links, headings and Make targets
validate-yaml: ## Lint repository YAML
validate-security: check-secrets ## Validate manifests and scan sources, renders and images
validate-manifests: validate-backup validate-readiness validate-cert-manager validate-secrets validate-kubernetes validate-helm validate-argocd validate-monitoring validate-logging validate-events ## Run every manifest and offline logic check below
validate-kubernetes: ## Render Kustomize and check standard manifests
validate-helm: ## Lint, render and schema-check application charts
validate-argocd: ## Check the bootstrap chart and GitOps resources
validate-monitoring: ## Check charts, resources, access, dashboards and rules
validate-logging: ## Validate Loki, Alloy, Tempo and ingress telemetry
validate-secrets: check-secrets ## Check controller, permissions and encrypted manifests
validate-cert-manager: ## Check signed chart, permissions and certificates
validate-events: audit-validate ## Validate the scoped runtime pilot and logging rules
audit-validate: ## Check audit policy scope and rotation limits
validate-backup: ## Test capture and recovery safeguards
validate-readiness: ## Test assessment logic
install-trivy: ## Install and verify the pinned project scanner
render-helm: ## Print rendered YAML (optional APP=name)

##@ GitOps (Nginx auto-sync)
argocd-install: ## Install the pinned chart on the dedicated cluster
argocd-upgrade: ## Apply a reviewed chart or values change
argocd-status: ## Inspect components, projects and applications
argocd-diff: ## Compare live Nginx with the revision Argo CD evaluated
argocd-verify: ## Require Synced and Healthy (optional REVISION=full-SHA)
argocd-diagnose: ## Inspect Nginx sync, rollout, endpoints and events
argocd-dashboard: ## Fallback tunnel only. Normally open https://argocd.localhost:8443

##@ Monitoring, logging and tracing
monitoring-crds: ## Print verified Operator CRDs for bootstrap review (use make -s)
monitoring-init: ## Create missing private inputs and stage alert routing
monitoring-status: ## Check all components, Git revisions, PVCs and URLs
monitoring-targets: ## List Prometheus targets and check internal connections
monitoring-alerts: ## Compare rule state with routing and suppression
monitoring-resources: ## Show CPU, memory and storage usage
monitoring-diagnose: ## Inspect discovery, restarts and cluster warnings
monitoring-forward: ## Debug only (APP=grafana, prometheus or alertmanager)
logging-init: ## Prepare Alloy position directories on the lab nodes
logging-status: ## Inspect GitOps, storage, coverage and recent ingestion
tracing-status: ## Verify Tempo, OTLP endpoints and recent ingress traces

##@ Credentials and certificates
credentials-status: ## Verify local logins, TLS pairs, expiry and reconciliation
monitoring-reset-grafana: ## Recover the lab admin login (requires confirmation)
sealed-secrets-status: ## Check controller and reconciliation health
sealed-secrets-crd: ## Print the verified upstream CRD for bootstrap
cert-manager-bootstrap: ## Print verified operator resources
render-cert-manager: ## Print GitOps workloads from the signed chart
certificate-status: ## Inspect controllers, issuers and public certificates
verify-https: ## Verify client trust and compare each served leaf
ca-create: status ## Create the signing CA once, with an encrypted backup (requires confirmation)
ca-verify: ## Verify the encrypted signing key backup on macOS
ca-restore: status ## Restore a missing signing CA from its backup (requires confirmation)

##@ Security checks on the running lab
pod-security: ## Inspect live Pod settings and preview admission policies
rbac-audit: ## Inspect live identities and verify access boundaries
image-inventory: ## List live container references and identities
security-status: ## Check pilot scope, streams and alert evaluation
security-test: ## Run the approved harmless detection checks
audit-status: ## Check protected K3s audit files and event structure
audit-enable: ## Install audit configuration and restart server (approval)
audit-rollback: ## Disable reviewed audit configuration and restart (approval)
production-readiness: ## Write private live evidence and K3s CIS review

##@ Backup and disaster recovery
install-restic: ## Verify the pinned macOS ARM64 client
backup-inventory: ## Inspect datastore, Docker volumes and claims
backup-init: ## Initialize approved storage (requires confirmation)
backup-list: ## List project recovery sets
backup-verify: ## Read and verify all repository data
backup-status: ## Probe the repository and refresh metrics
restore-test: ## Validate an isolated restore (optional SNAPSHOT=full-ID)
backup-retention: ## Preview retention only, no removal
backup-schedule: ## Print a daily LaunchAgent plist (BACKUP_HOUR=3)

##@ Infrastructure steps
infra-up: ## Initialise or start only the Colima VM
cluster-create: ## Create or resume the cluster on a running VM
cluster-start: ## Resume an existing cluster only
cluster-stop: ## Stop the cluster and leave the VM running
kubeconfig: ## Register or repair access without switching contexts

##@ Destructive operations
cluster-delete: ## Permanently delete the cluster and local data after confirmation

# Part 2. $@ is the requested target, so "make up" runs scripts/infra.sh up.

help help-all:
	@printf '%s\n' 'project2027 | local Kubernetes lab' \
	  'First checkout? Follow docs/runbooks/infrastructure-setup.md'
	@awk -v all='$(filter help-all,$@)' ' \
	  /^##@ / { everyday = sub(/ \*$$/, ""); show = everyday || all != ""; \
	            if (show) printf "\n%s\n", substr($$0, 5) } \
	  show && /^[a-z-]+:.*## / { name = $$0; sub(/:.*/, "", name); sub(/^.*## /, ""); \
	            printf "  make %-26s%s\n", name, $$0 }' Makefile

# Lifecycle. Argo CD has its own release, and Helm manages it.
preflight up status down infra-up cluster-create cluster-start cluster-stop kubeconfig cluster-delete:
	@/bin/bash scripts/infra.sh $@

argocd-install argocd-upgrade argocd-status argocd-dashboard argocd-diff argocd-verify argocd-diagnose:
	@/bin/bash scripts/argocd.sh $@

# Running services
urls:
	@/bin/bash scripts/urls.sh

monitoring-crds monitoring-status monitoring-targets monitoring-alerts monitoring-resources \
monitoring-diagnose monitoring-forward logging-init logging-status tracing-status:
	@/bin/bash scripts/monitoring.sh $@

monitoring-init monitoring-reset-grafana credentials-status sealed-secrets-status:
	@/bin/bash scripts/monitoring-logins.sh $@

security-status security-test:
	@/bin/bash scripts/security-events.sh $@

pod-security image-inventory certificate-status verify-https:
	@/bin/bash scripts/inspect.sh $@

audit-validate audit-status audit-enable audit-rollback:
	@/bin/bash scripts/audit.sh $@

rbac-audit:
	@/bin/bash scripts/rbac-audit.sh

ca-create ca-verify ca-restore:
	@swift scripts/lab-ca.swift $@

production-readiness:
	@python3 -IB scripts/readiness.py

backup install-restic backup-inventory backup-init backup-list backup-verify backup-status \
backup-retention backup-schedule restore-test:
	@python3 -IB scripts/backup.py $@

# Repository checks. "make ci" runs the checks shared with GitHub Actions.
# "make validate" adds local script checks, simulated lifecycle tests and
# hooks. Both work with the VM off.
validate-kubernetes validate-helm render-helm:
	@/bin/bash scripts/validate/workloads.sh $@

validate-argocd:
	@/bin/bash scripts/validate/argocd.sh

validate-monitoring:
	@/bin/bash scripts/validate/monitoring.sh

validate-logging:
	@/bin/bash scripts/validate/logging.sh

validate-secrets sealed-secrets-crd validate-cert-manager cert-manager-bootstrap render-cert-manager validate-events:
	@/bin/bash scripts/validate/security.sh $@

validate-backup:
	@python3 -IB tests/backup.py

validate-readiness:
	@python3 -IB tests/readiness.py

check-secrets:
	@set -o pipefail; git ls-files -z --cached --others --exclude-standard | xargs -0 ruby scripts/check-secrets.rb

validate-docs:
	@ruby scripts/check-links.rb

validate-yaml:
	@yamllint -c .yamllint.yaml .

validate-security:
	@/bin/bash scripts/trivy-cli.sh
	@ruby tests/trivy.rb
	@ruby scripts/trivy.rb

# validate-yaml already linted the checkout. Standalone Git hooks still run it.
validate:
	@SKIP=yamllint /bin/bash scripts/validate-repository.sh

install-helm:
	@/bin/bash scripts/helm-cli.sh install

install-trivy:
	@/bin/bash scripts/trivy-cli.sh $@

# Compatibility aliases for older callers. Keep them out of help.
.PHONY: doctor infra-down
doctor: preflight
infra-down: down
