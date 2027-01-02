# Local TLS and certificate lifecycle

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
