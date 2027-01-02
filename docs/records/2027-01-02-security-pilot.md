# Security pilot evidence on 2 January 2027

On ARM64 K3s v1.37.4+k3s1 with containerd 2.3.8-k3s1 and Linux
6.8.0-117-generic, the encrypted backup, repository check and isolated
database restore passed before the in-place restart. All three nodes
returned Ready. The server loaded all seven audit flags. File modes were
0700 for the directory and 0600 for the active file. Sampled events were
Metadata only. No forced rotation or rollback was performed.

The one-agent pilot loaded modern BPF and container plugin 0.7.6. One
approved id invocation produced a single identity rule event with the
correct namespace, pod and container. Loki recorded both exec stages
with status 101. Dashboard counts measure records, so a streaming request
may contribute twice. Secret watches were present. A five-minute search
found no request URI, user agent or body field names in the audit stream.
An initial UID rule also flagged routine setup, prompting a target UID
check. The pilot reported zero kernel drops in the initial sample.
Falco used 20m CPU and 54 MiB, the reader 11m and 48 MiB in one sample.
These are observations under light load, not sizing guarantees.

The probe reported unavailable time-of-check/time-of-use mitigation
tracepoints for connect, creat, open, openat and openat2. Treat file and
network arguments as potentially unreliable. Keep the existing mount and
capability limits. No production coverage claim follows from the exec
test. Critical activity was not deliberately induced. Verify the dashboard,
current log streams and local delivery again after each rollout.

## Post-merge verification of PR 40

Revision `988d26d` passed CI. All nine Applications were Synced and
Healthy and all 32 Prometheus targets were up. The corrected rule yielded
one attributed Notice for the Nginx identity check with no critical UID
alert. `make security-test CONFIRM=project2027` matched the exec and
runtime records in Loki. No duplicate Notice appeared in the two-minute
sample. This covers one agent only. All 14 deployed panel queries succeeded.
The RBAC panel returned no series during a window with no matching writes.
No request URI, user agent, body keys, original output fields or command
line keys matched a five-minute search of the two streams.

Three expected Forbidden reads of the Nginx Deployment under the default
platform-lab service account triggered `RepeatedAPIForbidden`. The existing
local Alertmanager reported the active `platform-warning` receiver.
At 03:35 UTC the rule had cleared and the alert was absent without
intervention. All five Loki and two Prometheus rules evaluated successfully
and were inactive. No external message was tested. No role, credential or
workload change is necessary for this test.
