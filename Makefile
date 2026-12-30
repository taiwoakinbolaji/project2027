SHELL := /bin/bash
.NOTPARALLEL:
.PHONY: help doctor infra-up infra-down cluster-create cluster-start cluster-stop \
        cluster-delete kubeconfig status validate validate-yaml validate-kubernetes \
        install-helm validate-helm render-helm ci up down

help:
	@printf '%s\n' \
	  'help             List local lab commands (default)' \
	  'doctor           Check prerequisites, configuration and target ownership' \
	  'infra-up         Initialise or start the dedicated Colima VM' \
	  'infra-down       Stop the lab cluster before stopping its VM' \
	  'cluster-create   Create or resume the lab and wait for readiness' \
	  'cluster-start    Resume an existing cluster and wait for readiness' \
	  'cluster-stop     Stop only the lab cluster, retaining its data' \
	  'cluster-delete   Permanently delete the lab after explicit confirmation' \
	  'kubeconfig       Register or repair access without switching contexts' \
	  'status           Check VM, Docker, K3d, API, nodes, pods and storage' \
	  'validate-yaml    Lint repository YAML with Yamllint' \
	  'validate-kubernetes  Render and strictly check Kubernetes manifests' \
	  'install-helm     Install or upgrade the pinned Helm CLI on PATH' \
	  'validate-helm    Lint, render and schema-check application charts' \
	  'render-helm      Print local Helm manifests (optional APP=name)' \
	  'ci               Run the GitHub Actions checks locally' \
	  'validate         Run CI checks, local checks, simulated tests and hooks' \
	  'up               Ensure VM, cluster, credentials and health' \
	  'down             Stop the cluster and VM without deleting them'

doctor infra-up infra-down cluster-create cluster-start cluster-stop cluster-delete kubeconfig status up down:
	@/bin/bash scripts/infra.sh $@

validate-yaml:
	@yamllint -c .yamllint.yaml .

validate-kubernetes:
	@/bin/bash scripts/validate-kubernetes.sh

install-helm:
	@/bin/bash scripts/helm.sh install

validate-helm render-helm:
	@/bin/bash scripts/validate-kubernetes.sh $@

ci: validate-yaml validate-kubernetes validate-helm

validate: ci
	@/bin/bash scripts/validate.sh
