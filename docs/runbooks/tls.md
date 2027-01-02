# Local TLS and certificate lifecycle

Read the [design decision](../decisions/0006-local-pki.md) before changing
trust. The signed Jetstack chart and app are v1.22.0. The [release matrix](https://cert-manager.io/docs/releases/)
covers Kubernetes 1.37.4, tested here on K3s Linux ARM64. The December
[security review](https://github.com/cert-manager/cert-manager/security/advisories)
includes GHSA-8cwq-6jg6-jvvx (private key disclosure via status), GHSA-8rvj-mm4h-c258
(direct challenges) and GHSA-f443-563f-h27j (ACME memory exhaustion).
The chosen release includes the fixes. Keep ACME disabled. Recheck before
upgrades and never copy Secret data, CSRs or raw controller logs into tickets.

## Installation

From the checkout root in macOS zsh use the [pinned tools](infrastructure-setup.md),
Xcode command line tools with Swift and Homebrew OpenSSL (tested 4.1.1).
Complete the Argo CD bootstrap and create the monitoring namespace first.
On a rebuild restore operator inputs before calling monitoring-init.
Do this before the first monitoring sync. Use only a reviewed main revision.
A deployment requires approval, including the existing Argo CD pair handoff.

```sh
set -eo pipefail
umask 077
export KUBECONFIG="$HOME/.kube/project2027.yaml"
export DOCKER_CONTEXT=colima-project2027
make status
test "$(kubectl config current-context)" = k3d-project2027
kubectl get nodes
kubectl get ns monitoring argocd
helm history argocd -n argocd
d=environments/local/cert-manager
p="$HOME/.config/project2027"
ca="$p/project2027-ca.crt"
make validate-cert-manager
```

Expect three Ready nodes, Active namespaces and strict validation. The
[Application](../../environments/local/applications/cert-manager.yaml)
records the archive hash and version. Helm 4.3.3 verifies the [official
OCI signature](https://cert-manager.io/docs/installation/helm/) against
the pinned keyring (fingerprint 1020CF3C033D4F35BAE1C19E1226061C665DF13E).
The only tolerated lint warning is the upstream v prefix. CI compares the
Git workloads byte for byte with the verified render. For upgrades review
the [values](../../platform/cert-manager/values.yaml), image indexes
(`docker buildx imagetools inspect IMAGE@sha256:DIGEST` must include
linux/arm64), chart annotations, CRD changes and operator RBAC. Regenerate
with `make -s render-cert-manager > platform/cert-manager/workloads/workloads.yaml`
on a branch. Run `make validate` and review the diff. Never install an
independent Helm release.

### Verify the CLI

Install cmctl v2.7.0 on Darwin ARM64. These commands use a checksum-pinned
Cosign 2.6.1 verifier for the upstream legacy signature bundle. Run in a
subshell so the working directory and environment stay local.

```sh
mkdir -p .local
(
  cd .local
  curl -fsSLO https://github.com/sigstore/cosign/releases/download/v2.6.1/cosign-darwin-arm64
  echo "54047052cf46f40a5c3c95a510db276e164ba77e096aea1ca1b733f770359689  cosign-darwin-arm64" | shasum -a 256 -c -
  chmod 700 cosign-darwin-arm64
  for f in checksums.txt checksums.txt.cosign.bundle cmctl_darwin_arm64; do
    curl -fsSLO "https://github.com/cert-manager/cmctl/releases/download/v2.7.0/$f"
  done
  ./cosign-darwin-arm64 verify-blob --bundle checksums.txt.cosign.bundle \
    --certificate-identity https://github.com/cert-manager/cmctl/.github/workflows/release.yaml@refs/tags/v2.7.0 \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com checksums.txt
  grep ' cmctl_darwin_arm64$' checksums.txt | shasum -a 256 -c -
  install -m 755 cmctl_darwin_arm64 cmctl
)
.local/cmctl version --client
```

Expect Verified OK, checksum OK and v2.7.0. Do not use an unverified binary.

### Bootstrap and sync

Confirm the API server Flannel source is still 10.42.0.0/32 as in the
[sealing controller procedure](security-basics.md#sealed-secrets). Recheck
before changing a route. The namespace enforces Restricted v1.37. Only
Prometheus reaches TCP 9402 from Pods. The API server reaches the webhook
on 10250. Egress uses the existing cluster default. The operator installs
six retained CRDs, the three accounts, scoped permissions and fail-closed
webhooks from the verified chart. SSA avoids large CRD annotations.
Wait for the CRDs before enabling the native admission policy and writers.

```sh
kubectl apply --server-side -f "$d/namespace.yaml"
make -s cert-manager-bootstrap | kubectl apply --server-side --dry-run=server -f -
make -s cert-manager-bootstrap | kubectl apply --server-side -f -
kubectl wait --for=condition=Established --timeout=60s \
  crd/{certificates,certificaterequests,issuers,clusterissuers}.cert-manager.io \
  crd/{orders,challenges}.acme.cert-manager.io
kubectl apply --server-side -f "$d/admission.yaml" -f "$d/access.yaml"
kubectl get validatingadmissionpolicy project2027-pki -o jsonpath='{.status.typeChecking}'
# Existing Argo CD installations only, if discovery is missing
make argocd-upgrade
```

Expect no type warnings. The Helm revision adds Certificate discovery.
Use manual Applications, no pruning, deletion finalizers, self-healing or
automatic sync. For a reviewed rollout before merge, set the source and
sync revision to the same full, pushed commit using a local patch first.
Once merged reapply the unmodified Application and check main. Existing
monitoring auto-sync must see all three new Secrets **before** merging
route changes.

```sh
sync_pki() {
  kubectl apply -f "environments/local/projects/$1.yaml"
  kubectl apply -f "environments/local/applications/$1.yaml"
  kubectl -n argocd patch application "$1" --type=merge \
    -p '{"operation":{"sync":{"revision":"main","prune":false}}}'
}
sync_pki cert-manager
kubectl -n argocd get application cert-manager
kubectl -n cert-manager get deployments,pods
.local/cmctl check api --wait=2m
```

Wait for Synced/Healthy, three 1/1 Deployments and API ready. The controller
issues certificates. The webhook defaults and validates requests. cainjector
copies the internal webhook CA into the two admission configurations.
The temporary startup Job is disabled. cmctl tests admission without
persisting a resource. No Kyverno installation, policies or Cosign CI job
were present at this baseline. Keep existing Trivy and Gitleaks gates.

### Signing authority and leaves

Use only with explicit approval of the lab CA, protected destination and
Keychain entry. No approved backup means stop before creation. The
[macOS helper](../../scripts/lab-ca.swift) creates a P-384 key in memory,
authenticates the archive with AES-256-GCM and saves a random 256-bit
password as project2027-ca-v1 for the login user. The encrypted file is
`~/.config/project2027/backups/project2027-ca-v1.sealed-backup`. Private
inputs never pass through temporary files or shell arguments. The helper
refuses overwrites. On rebuild follow [recovery](#recovery) instead.

```sh
mkdir -p "$p/backups"
# Only on initial creation with no signing material anywhere
make ca-create CONFIRM=project2027
make ca-verify
openssl x509 -in "$ca" -noout -dates -fingerprint -sha256
kubectl -n cert-manager get secret project2027-ca -o 'jsonpath={.data.tls\.crt}' |
  openssl base64 -d -A | cmp - "$ca"
kubectl apply --server-side -f "$d/issuer.yaml"
kubectl wait --for=condition=Ready clusterissuer/project2027 --timeout=90s
```

Expect archive authentication, a verified key match and CA self-signature,
identical public PEM and Ready=True. Record the public fingerprint separately.
Back up the public anchor, ciphertext and independently protected Keychain
recovery credential off-device after separate destination approval. Losing
the Mac can still lose both factors. A local decryption check does not prove
a cluster restore. Preserve [operator files](security-basics.md#protect-the-operator-files),
including original leaf keys, browser pins and client trust configuration.
Reissue managed leaves from Git instead of backing up ephemeral private keys.
Never restore the webhook CA as a lab issuer.

The operator controls the single ClusterIssuer. A namespaced Issuer would
require duplicating signing material. The controller reads its immutable
Secret from cert-manager via `--cluster-resource-namespace=cert-manager`.
No SelfSigned bootstrap controller or root Certificate can rotate this key.
Argo CD writes Certificate objects only in monitoring and argocd. The
[admission policy](../../environments/local/cert-manager/admission.yaml)
allows only the four names, matching Secrets, key policy and server usages.
Only the controller creates live requests. Its approval permission covers
only this signer. A ClusterIssuer by itself has no tenant isolation.
Test policy changes with server dry runs including a wrong hostname. For
future Kyverno deployment test equivalent identity, DNS, lifetime, key and
Secret protections before replacing any native rule.

For the original Argo CD operator pair, confirm the saved files, trust
the CA in project clients and approve the handoff before the first sync.
Skip this comparison after migration. Stop on a mismatch. No Helm,
SealedSecret or second Argo source may write these TLS Secrets.

```sh
test -s "$p/argocd/argocd.localhost.key"
kubectl -n argocd get secret argocd-server-tls -o 'jsonpath={.data.tls\.crt}' |
  openssl base64 -d -A | cmp - "$p/argocd/argocd.localhost.crt"
sync_pki lab-certificates
kubectl -n argocd get applications
kubectl get certificaterequests -A
make certificate-status
```

Wait for four Approved and Ready requests and both Applications healthy.
Complete [monitoring registration](monitoring.md) and run `make verify-https`,
`make monitoring-targets` and `make rbac-audit`. All four presented leaves
must match Git identities and the public parts of their live Secrets.

## Trust boundaries

HTTP carries requests and responses. HTTPS uses TLS to authenticate the
server, protect integrity and encrypt that connection. The client sends
SNI during the handshake, verifies the certificate chain back to its
trusted root and matches the hostname against a DNS subject alternative
name (SAN). Credentials still control application access. The holder proves
possession of its private key. A certificate signing request (CSR) supplies
a public key and requested identity. The issuer must authorize that identity.
An offline root normally signs an intermediate which signs leaves. Here
the root signs leaves directly. Keep trust confined to project clients.

| DNS SAN | TLS endpoint and Secret | Beyond the endpoint |
| --- | --- | --- |
| grafana.localhost | Traefik, monitoring/grafana-managed-tls | HTTP to Grafana with its own login |
| prometheus.localhost | Traefik, monitoring/prometheus-managed-tls | BasicAuth, HTTP to Prometheus |
| alertmanager.localhost | Traefik, monitoring/alertmanager-managed-tls | BasicAuth, HTTP to Alertmanager |
| argocd.localhost | TCP passthrough, argocd/argocd-server-tls | Argo CD terminates TLS and checks the session |
| node-metrics.monitoring.svc | node-metrics-tls, operator | Prometheus pins the exporter proxy certificate and uses a bearer token |

The last row is an internal target. Migrating it requires an overlapping
Prometheus CA pin and a verified proxy reload. Keep that certificate on
its [existing lifecycle](security-basics.md#verify-operator-credentials)
until both are tested. Traefik websecure (8443 in the Pod) remains mapped
through 443 to loopback 8443. Web (8000) serves nginx.lab.test through
80 on loopback 8080. A global redirect would break HTTP-only Nginx and
misroute the nonstandard host ports. No new redirect or public listener.
Use `dscacheutil -q host -a name grafana.localhost` and repeat for each
name. Expect loopback. Stop on a nonlocal answer. Keep hosts unchanged.

Use `curl -q --noproxy '*' --cacert "$ca" https://grafana.localhost:8443/api/health`.
For a browser, prefer a dedicated profile with its own approved trust store.
Safari and Chrome may use macOS trust. With separate permission, verify
the fingerprint independently, import only the public certificate in
Keychain Access, login keychain, and restrict trust to SSL and the approved
names where supported. If scope cannot be enforced keep using explicit
client trust. Remove only the approved trust entry when retiring the CA.
Never blindly trust an endpoint copy or turn verification off.

Backend re-encryption establishes a second verified TLS connection after
termination. This lab uses passthrough for Argo CD. Internal Argo CD RPCs
can use TLS with default self-signed identities. Do not infer verified
peer identity from encryption alone. Kubernetes API clients use cluster
trust and tokens. Admission uses the injected webhook CA for server
authentication. Mutual TLS would additionally authenticate client
certificates. No mesh or workload-wide mutual TLS. Prometheus scrapes
cert-manager over HTTP and uses HTTPS for the API, kubelet and node proxy.
Grafana queries Prometheus, Loki and Tempo over private HTTP. Traefik
sends OTLP to Alloy, Alloy forwards logs to Loki and traces to Tempo
without end-to-end TLS. Keep the namespace and port restrictions.
Kyverno has no live communication path here.

Review `make rbac-audit` at upgrades. K3s datastore Secret encryption is
disabled. Traefik and the cert-manager controller can list Secrets across
namespaces. cainjector reads Secrets in cert-manager and updates only
the named webhooks. The webhook can update only its serving CA. Controller
leaf Secret writes are namespace-wide in monitoring and argocd including
deletion for temporary keys. Challenge list/watch is needed by the shared
informer even though ACME issuance is disabled. These privileges, cluster
admins, VM backups, host access and Pod writers remain sensitive. Keep the
lab single-tenant. Assess encryption with a tested datastore recovery plan
and isolate the offline root before widening access.

## Renewal

Each [Certificate](../../environments/local/cert-manager/certificates) requests
one DNS name, ECDSA P-256, digital signature and server auth. No wildcards.
Allow 90 days, renew 30 days early and generate a new key on each issuance.
Check the actual dates and scheduled renewal in `make certificate-status`.
The controller owns the generated TLS Secret independently of the Certificate
lifetime. Traefik watches its Ingress references. Argo CD v3.6.7 requires
the [settings label](https://github.com/argoproj/argo-cd/blob/v3.6.7/util/settings/settings.go)
on its fixed Secret to reload. Check the served serial after every change.

Only after approval record the before and after results of this controlled
leaf renewal. Use the installation environment and a working route.

```sh
leaf_info() {
  openssl s_client -connect 127.0.0.1:8443 -servername grafana.localhost \
    -verify_hostname grafana.localhost -verify_return_error -CAfile "$ca" </dev/null |
    openssl x509 -noout -dates -serial -pubkey
}
leaf_info
.local/cmctl renew grafana -n monitoring
kubectl get certificate grafana -n monitoring -w
# Stop watching after the revision increments and Ready is True
make verify-https
leaf_info
```

Expect a different serial and public key, fresh dates and a matching served
leaf. This tests forced issuance. Verify the automatic scheduler separately
after renewalTime by checking revision and the served certificate. A paused
Colima VM cannot renew certificates.

Start CA migration at least 180 days before expiry. Never issue beyond
the signer lifetime. cert-manager [does not enforce that bound or reissue
all existing leaves after CA Secret changes](https://cert-manager.io/docs/configuration/ca/).
Review and approve a second immutable CA, archive, signer grant and
temporary admission allowlist. Distribute overlapping public trust first.
Switch issuer references through Git and verify each new chain and serial.
Retire old trust and authority only after all consumers migrate. Never
automatically rotate the root. For a suspected compromise isolate access,
remove compromised trust immediately, investigate cluster and host access,
replace credentials and rebuild trust from a clean authority. A CA issuer
does not run a revocation service. Deleting a Secret cannot revoke a copy.

## Diagnosis

Use `make certificate-status`, `make verify-https`, `make monitoring-targets`
and `make monitoring-alerts`. In Grafana Explore select Prometheus.
Check three up targets and four expiry series. The exporter label name
identifies the leaf. The target namespace may displace the leaf namespace
to exported_namespace. Verify labels after each Operator upgrade.

```promql
up{job="monitoring/cert-manager"}
certmanager_clusterissuer_ready_status{name="project2027",condition="True"}
certmanager_certificate_ready_status{issuer_name="project2027",condition="True"}
(certmanager_certificate_not_after_timestamp_seconds{issuer_name="project2027"} - time()) / 86400
certmanager_certificate_renewal_timestamp_seconds{issuer_name="project2027"} - time()
```

The existing Alertmanager receives warnings for persistent non-readiness,
expiry inside 14 days and missing coverage. TargetDown covers scrape failure.
A successful scrape alone does not prove webhook admission. Run
`.local/cmctl check api --wait=30s` and check the Service endpoints,
server route and injected bundle on a timeout. For a stuck request run
`kubectl get certificaterequests -A` and `.local/cmctl status certificate grafana -n monitoring`.
Check signer permissions, name, issuer readiness and event reasons before
retrying. Never approve an unexpected CSR. For wrong SNI check Ingress
references and the Argo CD label, then compare serials again. Do not delete
keys. Check `kubectl top pods -n cert-manager`, `kubectl top nodes` and
the existing Grafana views before resizing. Total requests are 60m CPU,
128Mi memory. Total limits are 700m and 448Mi on the unchanged 4 CPU,
8 GiB, 100 GiB profile.

The static signer has no leaf Certificate metric. Check the CA with
`make certificate-status` monthly (180-day gate). This also checks the
separate webhook authority (14-day gate). No verified native serving
leaf expiry series. Monitor API readiness independently. Readiness plus
request status covers issuance failure. ACME failure signals are irrelevant
until enabled.

## Future public issuance

Only for an owned public domain in a separately approved environment,
start with a Let's Encrypt staging Issuer before production. Use separate
ACME account Secret references, recoverable encrypted account backups and
a distinct production trust check. [HTTP-01](https://letsencrypt.org/docs/challenge-types/)
needs public DNS and inbound port 80 to the challenge path. It cannot
issue wildcards. DNS-01 publishes a public TXT record below
_acme-challenge and supports wildcards. Check authoritative propagation,
cleanup and rate limits. Restrict [Route 53](https://cert-manager.io/docs/configuration/acme/dns01/route53/)
changes to the challenge zone, names and TXT records, with only the necessary
discovery and change-status reads. Prefer short-lived AWS workload identity
over static keys. Review solver permissions, validation, monitoring and
admission before enabling ACME. Never expose this cluster for validation.

## Verification record

On 2 January 2027 the ARM64 lab verified the signed chart, API dry runs,
wrong-SAN rejection, Ready issuer, four signed leaves, relative validity,
encrypted archive decryption and Argo CD settings reload. The original
Argo CD files, monitoring fallback and node proxy pair were retained.
Scheduled renewal, CA migration, off-device backup, full restoration,
browser trust changes, public ACME and destructive recovery remain untested.

## Recovery

Before handoff, retain the original operator files, public pins and the
monitoring-tls Secret. Check the original Argo CD public certificate against
the live Secret and confirm a private owner-only key file exists. Record
`helm -n argocd history argocd` and the last working Git revision.
Never remove CRDs, the namespace, signing keys or PVCs to roll back.

For a monitoring failure, revert the Ingress TLS references through Git to
monitoring-tls and use the old monitoring.crt client pin until all three SNI
checks pass. Preserve middleware. If only a new leaf is wrong, correct Git
and sync the Certificate Application first. To relinquish Argo CD TLS, obtain
explicit approval, stop syncing its declaration, orphan the target Secret
(owner references are disabled), then retire only that Certificate and
restore the saved pair using the [original procedure](argocd.md). Changing
the active pair invalidates pins. Retest authentication before leaving the
administrator session. For a controller regression use the previous reviewed
render compatible with the CRD storage version. Never downgrade a CRD blindly.
For an Argo bootstrap regression inspect history, preview the prior revision
with `helm rollback argocd REVISION -n argocd --dry-run=server` and after
approval repeat with `--wait` instead of dry run. Verify all Applications.

For a missing CA on a trusted replacement lab, re-establish bootstrap first,
verify the matching public anchor, encrypted archive and login Keychain item
with `make ca-verify`. After approval and only with the original Secret absent
use `make ca-restore CONFIRM=project2027`, then recheck issuer, reissue
leaves and verify clients. If custody is uncertain treat it as compromise.
Never create an unrelated replacement CA under an existing trust identity.
