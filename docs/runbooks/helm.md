# Helm client and packaging

Use this runbook to install the pinned client or package a new application.
Choose one package format per application. [Nginx](../../applications/nginx/)
uses Kustomize. Run `kubectl kustomize applications/nginx` to see the three
objects Argo CD compares. Review the [shared policies](../../environments/local/namespaces/platform-lab/)
separately. K3s supplies the shared Traefik controller. Each application
owns its route to its own Service.

Helm targets skip Kustomize directories. The
[Argo CD release](../../bootstrap/argocd/) has a separate bootstrap lifecycle. Storage, networking and security exercises stay under
[`tests/kubernetes/`](../../tests/kubernetes/). K3s owns Traefik and both CRD releases
through its [Helm controller](../architecture/kubernetes-cluster.md#packaged-services-and-storage).
Never change those releases with the Helm client.

## Install and validate

Use one `helm` on PATH for Terminal, Make and release operations.
The [Helm CLI script](../../scripts/helm-cli.sh) pins [Helm 4.3.3](https://github.com/helm/helm/releases/tag/v4.3.3)
for [Kubernetes 1.37](https://helm.sh/docs/topics/version_skew/).
From the checkout root in zsh, inspect the existing installation.

```sh
type -a helm
```

No result is normal on a fresh Mac. On Apple Silicon, `make install-helm`
installs into `/usr/local/bin/helm` or replaces a standalone binary there.
This affects other projects. Check their Helm version and plugin requirements
first. For a Homebrew or other package-managed client, use its manager to
obtain the pinned version and avoid installing another copy. Stop if multiple
paths appear and resolve ownership before upgrading.

```sh
make install-helm
type -a helm
helm version --short
make validate-helm
make render-helm
```

The installer checks the downloaded archive against its pinned SHA-256
and verifies the extracted version before installing. Only the system
directory and binary installation may prompt for administrator access.
Run Make as your own user. An existing matching client is reused. After
verifying `/usr/local/bin/helm`, the installer removes only a byte-identical
old project cache binary for this version. Helm settings, plugins and releases
stay in place. For a rollback, reinstall the previous verified release in
the same location. Validation requires the version pinned in this checkout.

Routine checks never install Helm. A missing or mismatched binary stops
`make preflight` and Helm validation. GitHub Actions runs the installer separately in its temporary
tools directory on Linux AMD64.

Expect `v4.3.3` with build metadata. With no charts both targets report
the skip and render no YAML. With charts, validation requires strict lint,
renders locally with CRDs and checks the stream against the same pinned
schemas as standard manifests. Rendering prints YAML to stdout. Keep
rendered output private and out of Git. On checksum failure stop and verify
the published archive before retrying. For client upgrades review Kubernetes
compatibility and update the version and both hashes together.

## Package layout and overrides

For Helm, use one `applications/<release>/` directory per independently managed
application. The directory name supplies the release name and dedicated
local namespace. Use a reviewed upstream chart where suitable. Pin it
as an exact dependency in `Chart.yaml` when packaging with a parent chart.
Only add custom templates for requirements the upstream chart cannot meet.

- `Chart.yaml` records package metadata and exact dependency versions.
  After an intentional dependency change, run `helm dependency update "$chart"`
  in the selected chart below and review and commit `Chart.lock`. Routine
  validation uses `helm dependency build` with that lock. Downloaded
  dependency archives stay out of Git. Charts without dependencies need no lock.
- `values.yaml` supplies defaults when needed. Commit local overrides in
  `values-local.yaml` beside it. The local file wins on matching keys.
  Use the same files for lint, rendering and the Application. Never
  commit credentials or use an ad hoc override to change resource ownership.

## Deliver a Helm application

Argo CD is the only workload writer. Register a new chart as a
[reviewed Application](argocd.md#ownership-and-recovery) with
manual sync first. Do not run `helm install`, `helm upgrade` or
`helm rollback` against an application. Helm directly manages only the
[Argo CD bootstrap release](../../bootstrap/argocd/).
