# Image scan on 2 January 2027

On 2027-01-02 Trivy 0.77.0 used the 2026-12-31 07:08 UTC database.
All 21 distinct Pod imageIDs matched. K3s and the proxy were running
in Docker, K3d tools was cached and BusyBox was a manual lab input.
Index, Linux ARM64 child and config are SHA-256 **prefixes** for comparison
only. Use the full report and registry for pins. Counts are package/target
occurrences in critical/high/medium/low/unknown order, then with/without
a listed fix. Replicas are counted once.

| Image and tag where specified | Index | ARM64 | Config | C/H/M/L/U | Fix/no fix |
| --- | --- | --- | --- | --- | --- |
| mirrored-coredns-coredns:1.15.0 | 0a9d8c8ddf34 | 3fcf76a17b93 | 4159586e8ac9 | 0/19/11/0/5 | 32/3 |
| klipper-helm:v0.14.2-build20261207 | 16eb9e59f826 | 1e59ba32677a | 1a2492164ce1 | 0/22/10/2/0 | 34/0 |
| k3d-proxy:5.9.0 | 7be40abfeb6a | 005e00e0ee3e | 1cf6e249ae3b | 9/219/225/83/2 | 536/2 |
| k3d-tools:5.9.0 | c57abce697e6 | 04178c950623 | fb7a43edeeef | 0/42/48/46/0 | 132/4 |
| klipper-lb:v0.4.18 | fb8981e8c235 | 922ab25aaaf0 | 933d964f2a40 | 0/6/4/2/0 | 12/0 |
| local-path-provisioner:v0.0.38 | fda898fc8224 | aa17739de63d | 2a7d9176ef86 | 0/6/2/0/0 | 8/0 |
| mirrored-metrics-server:v0.9.1 | 9b0ba1926e1d | 4d400733c584 | 9edf12f63afc | 0/12/18/3/1 | 34/0 |
| mirrored-library-traefik:3.8.1 | e7db1d52872c | fa2ec494851c | 4add254ef21d | 0/19/38/13/0 | 70/0 |
| k3s:v1.37.4-k3s1 | df13d70f3ae9 | b4ed38822387 | 1604b24a03d4 | 0/10/16/2/1 | 24/5 |
| loki | 4c86f2ad5003 | a9d83124c7e1 | 18be97919805 | 0/5/22/0/0 | 27/0 |
| nginx:1.30.9-alpine | 83cc137be609 | 5cb308c346c6 | 894d1b515cd2 | 0/9/7/3/0 | 19/0 |
| busybox:1.37.0-glibc | 555de78fa64c | 049bef498eca | a820ce839666 | 0/0/0/0/0 | 0/0 |
| sealed-secrets-controller:0.41.2 | e63ec6ec2b12 | 1d6f74df5ed3 | cec9a0ca26ae | 0/7/4/0/2 | 13/0 |
| argocd:v3.6.7 | a7a33ec4006a | c98105d4e094 | 392b56624a44 | 1/34/188/9/3 | 158/77 |
| redis:8.6.4-alpine | 2cc044fc5a07 | 8767d84b0adc | bc7388e40963 | 0/24/23/25/0 | 72/0 |
| alloy | b209f37fad44 | 4fcc7e19b6b0 | c99a2cd8c4c9 | 0/3/70/5/0 | 39/39 |
| tempo:3.1.2 | 9864b014568a | 89a68dff5668 | 6d86a695c11a | 0/8/21/0/3 | 32/0 |
| node-exporter:v1.13.1-distroless | dbc46b5381ae | e75a2d5f4bb0 | 98d061087983 | 0/6/2/0/1 | 9/0 |
| kube-rbac-proxy:v0.23.1 | c280684dd237 | 932be6bae131 | d3c2a8089e69 | 0/7/10/0/1 | 18/0 |
| grafana:13.4.1-distroless | f7c88e29d25c | 1dac087f6883 | 2d58df057a1d | 0/85/127/0/0 | 212/0 |
| kube-state-metrics:v2.21.0 | f087de8d12aa | 081d17a6630e | e8607e8e1f3c | 0/0/4/0/0 | 4/0 |
| prometheus-operator:v0.96.0 | a723905fc35f | 25271ce784a0 | c803aaae5274 | 0/0/7/0/0 | 7/0 |
| prometheus-config-reloader:v0.96.0 | 02d6d5a3370d | f28674a7119a | 89bb135f547d | 0/0/0/0/0 | 0/0 |
| alertmanager:v0.35.1-distroless | 5d57a25a99ac | 52f7c1851332 | e0c0dba7e5df | 0/14/20/0/2 | 36/0 |
| prometheus:v3.17.0-distroless | 733d21052814 | 66d00b2c31f0 | aece94d6f5e2 | 0/12/11/0/0 | 23/0 |

K3s owns CoreDNS, the Traefik installer, ServiceLB, storage provisioner,
metrics server and Traefik. K3d owns node lifecycle and the proxy.
Argo chart 10.21.1 owns controller, server, repo server, copyutil, Redis
and hook inputs. Stack 96.14.0 supplies the Operator, reloader (init and
sidecar), Prometheus, Alertmanager, node exporter and RBAC proxy, Grafana
and kube-state-metrics. Loki 22.8.4 and Alloy 1.17.0 select digest-only
images matching 3.7.11 and v1.23.0. Tempo 3.2.2 and Sealed Secrets 2.22.0
supply the other controllers. Nginx comes from the application Kustomization.

* 25 images, 2 with critical and 21 with high findings. 1,681 occurrences
  across 544 advisory IDs, 751 OS and 930 Go binary findings. Totals were
  10/569/888/193/21. Vendor data marked 1,551 fixed and 130 affected.
  No image secret matches or detected EOL flags. OS unknown for BusyBox,
  K3s, local-path, Operator and reloader. BusyBox yielded no package targets.
  Absence of findings cannot establish coverage of static or bundled code.
* No supported Python, Java, Node or Go dependency inputs were detected
  in Git. Zero dependency targets is a coverage limit. No Terraform roots
  or local Helm application charts yet. Raw source checks found 8 high,
  18 medium and 5 low. Eight render files added 2 high, 30 medium and
  27 low. Source and rendered findings overlap.
* Review networking write grants against the RBAC audit. Node exporter
  needs host networking and mounts for interface and node metrics. Alloy
  uses group 0 for log access as a non-root UID. Retain the read-only log
  mount, NetworkPolicies, token restrictions and proxy TLS. Review the
  Argo copyutil resource budget and Secret roles on chart updates.
  The argocd-cm sensitive-key alert identified application.instanceLabelKey,
  a tracking label, with no exposed credential. No alert was suppressed.
  Recheck actual root, capabilities, escalation and host access with
  `make pod-security` and identities with `make rbac-audit`.
* A sequential cold image pass took 99 seconds with about 324 MiB peak
  scanner RSS. A warm full security pass took 80 seconds including charts.
  Database and analysis cache used about 1.9 GiB on the Mac. Local
  verification included signed checksums, native exception replay,
  expiry and failure tests, redacted Gitleaks and live inventory.
  No live upgrade or end-to-end restore was attempted.
