# Start with docs/runbooks/infrastructure-setup.md for a fresh Mac.
SHELL := /bin/bash
AUDIT := audit-validate audit-status audit-enable audit-rollback
.PHONY: $(AUDIT) validate-events security-status security-test
# Keep lifecycle operations sequential within a single Make invocation.
.NOTPARALLEL:
BACKUPS := install-restic backup-inventory backup-init backup backup-list backup-verify backup-status backup-retention backup-schedule restore-test
.PHONY: $(BACKUPS) validate-backup production-readiness validate-readiness
LIFECYCLE := preflight up status down infra-up cluster-create cluster-start cluster-stop kubeconfig cluster-delete
MANIFESTS := validate-cert-manager cert-manager-bootstrap render-cert-manager certificate-status verify-https pod-security validate-secrets sealed-secrets-crd \
             validate-kubernetes validate-helm render-helm validate-argocd validate-monitoring validate-logging
ARGOCD := argocd-install argocd-upgrade argocd-status argocd-dashboard argocd-diff argocd-verify argocd-diagnose
MONITORING := credentials-status sealed-secrets-status monitoring-crds monitoring-init monitoring-status monitoring-targets monitoring-alerts monitoring-resources \
              monitoring-diagnose monitoring-forward monitoring-reset-grafana logging-init logging-status tracing-status
.PHONY: install-trivy image-inventory validate-security validate-manifests
.PHONY: $(ARGOCD) $(MONITORING)
.PHONY: rbac-audit check-secrets validate-docs help help-all $(LIFECYCLE) doctor infra-down install-helm validate-yaml $(MANIFESTS) ci validate

help:
	@printf '%s\n' \
	  'project2027 | local Kubernetes lab' \
	  'First checkout? Follow docs/runbooks/infrastructure-setup.md' \
	  '' \
	  'Getting started' \
	  '  make preflight            Check tools, configuration and target ownership' \
	  '  make install-helm         Install or upgrade the shared Helm CLI' \
	  '' \
	  'Daily operations' \
	  '  make up                   Start the lab, creating missing resources' \
	  '  make status               Check VM, Docker, cluster, API, nodes, pods and storage' \
	  '  make backup               Capture an encrypted recovery set' \
	  '  make down                 Stop the cluster and VM, retaining data' \
	  '' \
	  'Validation' \
	  '  make validate             Run all repository checks before committing' \
	  '' \
	  'Advanced' \
	  '  make help-all             Show all commands, including recovery and targeted checks'

help-all: help
	@printf '%s\n' \
	  '' \
	  'Targeted checks and previews' \
	  '  make ci                   Run just the GitHub Actions checks locally' \
	  '  make install-trivy        Install and verify the pinned project scanner' \
	  '  make validate-security    Validate manifests and scan sources, renders and images' \
	  '  make image-inventory      List live lab container references and identities' \
	  '  make validate-docs        Check documentation links and headings' \
	  '  make validate-yaml        Lint repository YAML' \
	  '  make validate-kubernetes  Render Kustomize and check standard manifests' \
	  '  make validate-helm        Lint, render and schema-check application charts' \
	  '  make validate-argocd      Check the bootstrap chart and GitOps resources' \
	  '  make render-helm          Print rendered YAML (optional APP=name)' \
	  '' \
	  'GitOps (Nginx auto-sync)' \
	  '  make argocd-install       Install the pinned chart on the dedicated cluster' \
	  '  make argocd-upgrade       Apply a reviewed chart or values change' \
	  '  make argocd-status        Inspect components, projects and applications' \
	  '  make argocd-diff          Compare live Nginx with the revision Argo CD evaluated' \
	  '  make argocd-verify        Require Synced and Healthy (optional REVISION=full-SHA)' \
	  '  make argocd-diagnose      Inspect Nginx sync, rollout, endpoints and events' \
	  '  make argocd-dashboard     Fallback tunnel only. Normally open https://argocd.localhost:8443' \
	  '' \
	  'Workload identity and credentials' \
	  '  make pod-security         Inspect live Pod settings and preview admission policies' \
	  '  make rbac-audit           Inspect live identities and verify access boundaries' \
	  '  make production-readiness  Write private live evidence and K3s CIS review' \
	  '  make validate-readiness   Test assessment logic without cluster access' \
	  '  make credentials-status   Verify local logins, TLS pairs, expiry and reconciliation' \
	  '  make audit-validate       Check policy scope and rotation limits offline' \
	  '  make audit-status         Check protected K3s audit files and event structure' \
	  '  make validate-events      Validate the scoped runtime pilot and logging rules' \
	  '  make security-status      Check pilot scope, streams and alert evaluation' \
	  '  make security-test        Run the approved harmless detection checks' \
	  '  make validate-cert-manager Check signed chart, permissions and certificates' \
	  '  make cert-manager-bootstrap Print verified operator resources' \
	  '  make render-cert-manager  Print GitOps workloads from the signed chart' \
	  '  make ca-verify            Verify the encrypted signing key backup on macOS' \
	  '  make verify-https         Verify client trust and compare each served leaf' \
	  '  make certificate-status   Inspect controllers, issuers and public certificates' \
	  '  make validate-secrets     Check controller, permissions and encrypted manifests' \
	  '  make sealed-secrets-crd   Print the verified upstream CRD for bootstrap' \
	  '  make sealed-secrets-status Check controller and reconciliation health' \
	  '' \
	  'Backup and disaster recovery' \
	  '  make install-restic       Verify the pinned macOS ARM64 client' \
	  '  make validate-backup      Test capture and recovery safeguards offline' \
	  '  make backup-inventory     Inspect datastore, Docker volumes and claims' \
	  '  make backup-init          Initialize approved storage (requires confirmation)' \
	  '  make backup-list          List project recovery sets' \
	  '  make backup-verify        Read and verify all repository data' \
	  '  make backup-status        Probe the repository and refresh metrics' \
	  '  make restore-test         Validate an isolated restore (optional SNAPSHOT=full-ID)' \
	  '  make backup-retention     Preview retention only, no removal' \
	  '  make backup-schedule      Print a daily LaunchAgent plist (BACKUP_HOUR=3)' \
	  '' \
	  'Monitoring' \
	  '  make validate-monitoring  Check charts, resources, access, dashboards and rules' \
	  '  make validate-logging     Validate Loki, Alloy, Tempo and ingress telemetry' \
	  '  make logging-init         Prepare Alloy position directories on the lab nodes' \
	  '  make tracing-status       Verify Tempo, OTLP endpoints and recent ingress traces' \
	  '  make logging-status       Inspect GitOps, storage, coverage and recent ingestion' \
	  '  make -s monitoring-crds   Print verified Operator CRDs for bootstrap review' \
	  '  make monitoring-init      Create missing private inputs and stage alert routing' \
	  '  make monitoring-alerts    Compare rule state with routing and suppression' \
	  '  make monitoring-status    Check all components, Git revisions, PVCs and URLs' \
	  '  make monitoring-targets   List Prometheus targets and check internal connections' \
	  '  make monitoring-resources Show CPU, memory and storage usage' \
	  '  make monitoring-diagnose  Inspect discovery, restarts and cluster warnings' \
	  '  make monitoring-forward   Debug only (APP=grafana, prometheus or alertmanager)' \
	  '' \
	  'Advanced operations' \
	  '  make infra-up             Initialise or start only the Colima VM' \
	  '  make cluster-create       Create or resume the cluster on a running VM' \
	  '  make cluster-start        Resume an existing cluster only' \
	  '  make cluster-stop         Stop the cluster and leave the VM running' \
	  '  make kubeconfig           Register or repair access without switching contexts' \
	  '  make monitoring-reset-grafana  Recover the lab admin login (requires confirmation)' \
	  '  make audit-enable         Install audit configuration and restart server (approval)' \
	  '  make audit-rollback       Disable reviewed audit configuration and restart (approval)' \
	  '' \
	  'Destructive operations' \
	  '  make cluster-delete       Permanently delete the cluster and local data after confirmation' \
	  '' \
	  'Help and documentation' \
	  '  make help                 Return to the everyday command list' \
	  '  docs/runbooks/infrastructure-automation.md'

validate-backup:
	@python3 -IB tests/backup.py

production-readiness:
	@python3 -IB scripts/readiness.py

validate-readiness:
	@python3 -IB tests/readiness.py

$(BACKUPS):
	@python3 -IB scripts/backup.py $@

# $@ is the requested target. For example, "make up" runs scripts/infra.sh up.
# This prepares Colima, K3d and kubectl access. Argo CD has its own release.
$(LIFECYCLE):
	@/bin/bash scripts/infra.sh $@

$(MONITORING):
	@/bin/bash scripts/monitoring.sh $@

# Helm manages Argo CD. Register each Application separately after installation.
$(ARGOCD):
	@/bin/bash scripts/argocd.sh $@

# Compatibility aliases for older callers.
doctor: preflight
infra-down: down

install-helm:
	@/bin/bash scripts/helm-cli.sh install

$(AUDIT):
	@/bin/bash scripts/audit.sh $@

security-status security-test:
	@/bin/bash scripts/monitoring.sh $@

.PHONY: ca-create ca-verify ca-restore
ca-create ca-restore: status
ca-create ca-verify ca-restore:
	@swift scripts/lab-ca.swift $@

rbac-audit:
	@/bin/bash scripts/rbac-audit.sh

check-secrets:
	@set -o pipefail; git ls-files -z --cached --others --exclude-standard | xargs -0 ruby scripts/check-secrets.rb

validate-secrets: check-secrets

validate-docs:
	@ruby scripts/check-links.rb

validate-yaml:
	@yamllint -c .yamllint.yaml .

$(MANIFESTS):
	@/bin/bash scripts/validate-manifests.sh $@

install-trivy:
	@/bin/bash scripts/trivy-cli.sh $@

image-inventory:
	@/bin/bash scripts/validate-manifests.sh $@

validate-security: check-secrets
	@/bin/bash scripts/trivy-cli.sh
	@ruby tests/trivy.rb
	@ruby scripts/trivy.rb

# "make ci" runs the checks shared with GitHub Actions. "make validate" adds
# local script checks, simulated lifecycle tests and hooks. Both work with the VM off.
ci: check-secrets validate-docs validate-yaml validate-security

validate-manifests: validate-backup validate-readiness validate-cert-manager validate-secrets validate-kubernetes validate-helm validate-argocd validate-monitoring validate-logging

validate-events: audit-validate
	@/bin/bash scripts/validate-manifests.sh $@

validate-manifests: validate-events

# validate-yaml already linted the checkout. Standalone Git hooks still run it.
validate: ci
	@SKIP=yamllint /bin/bash scripts/validate-repository.sh
