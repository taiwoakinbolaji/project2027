# ADR 0006 — Local certificate authority and deployment boundary

Accepted on 2027-01-02.

The lab needs automatic leaf renewal on private names while retaining the Argo CD
TCP route and Traefik HTTP authentication. Public ACME cannot validate localhost.
There is no reusable project CA. A separate offline root with a replaceable
online intermediate would reduce root exposure but needs independent custody
and a second ceremony. For this single-admin lab use an explicitly approved
five-year P-384 signing root with path length zero, no automatic root renewal
and no system trust. An immutable Secret and encrypted local copy reduce
accidental loss. They do not protect against a privileged cluster or host
reader. Prefer offline custody before sharing the cluster.

Use the verified upstream OCI chart to render Git inputs. Its unconditional
admission webhooks require cluster access outside the workload writer's role.
Keep those, CRDs, scoped RBAC, ServiceAccounts, admission controls and the
ClusterIssuer in operator bootstrap. Render the three Deployments and Services
from the same package into a manual Application. A second manual Application
owns four explicit Certificates after issuer readiness. Never grant Argo CD
ownership of generated Secrets. Review the extra trust placed in anyone able
to change controllers, sync Applications or mount Secrets in these namespaces.

Rollback by syncing the previously verified controller revision compatible
with the installed CRDs. Keep CRDs, namespace, signing material and leaf Secrets.
Before the first issue, stop at any failed readiness gate. Existing routes
continue to serve. After handoff use the [TLS recovery procedure](../runbooks/tls.md#recovery).
Restore the previous Argo CD Helm revision only after retiring the new
Applications. Changing discovery first makes the Certificates invisible.
