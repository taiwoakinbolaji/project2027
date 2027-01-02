"""Operator-only, read-only assessment. Never relay subprocess output or persist raw objects."""
from collections import Counter
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote

sys.path.insert(0, str(Path(__file__).resolve().parent))
import cis

ROOT = Path(__file__).resolve().parents[1]
BASE = Path.home() / ".config/project2027"
SERVER = "k3d-project2027-server-0"
NODES = [SERVER, "k3d-project2027-agent-0", "k3d-project2027-agent-1"]
KUBE = ["kubectl", "--kubeconfig", str(Path.home() / ".kube/project2027.yaml"),
        "--context", "k3d-project2027", "--request-timeout=15s"]
DOCKER = ["docker", "--context", "colima-project2027"]
PHASE = "initialization"


def run(*args, required=True, merged=False):
    p = subprocess.run(args, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT if merged else subprocess.DEVNULL,
                       text=True, timeout=180, errors="replace")
    if required and p.returncode:
        raise RuntimeError("collection failed")
    return p.stdout if required else (p.returncode, p.stdout)


def get(resource):
    return json.loads(run(*KUBE, "get", resource, "-A", "-o", "json"))["items"]


def name(obj):
    m = obj["metadata"]
    return m.get("namespace", "-") + "/" + m["name"]


def startup(lines):
    # Only the last launch of this container. Never store paths, arguments or log lines.
    info = {}
    loaded = set()
    for line in lines.splitlines():
        hit = re.search(r"Running kube-(apiserver|controller-manager|scheduler) ", line)
        if hit:
            component = hit[1]
            if component == "apiserver":
                loaded.clear()
                info["admission"] = []
            f = info[component] = {}
            for key, value in re.findall(r'--([\w-]+)=([^\s"]+)', line):
                if key in ("anonymous-auth", "profiling", "authorization-mode", "bind-address",
                           "use-service-account-credentials", "service-account-lookup",
                           "service-account-extend-token-expiration", "tls-cipher-suites"):
                    f[key] = value
                elif key in ("audit-log-maxage", "audit-log-maxbackup", "audit-log-maxsize") and value.isdecimal():
                    f[key] = int(value)
                elif key in ("kubelet-client-certificate", "kubelet-client-key", "kubelet-certificate-authority",
                             "service-account-key-file", "service-account-private-key-file", "root-ca-file",
                             "tls-cert-file", "tls-private-key-file", "client-ca-file", "token-auth-file",
                             "audit-log-path", "audit-policy-file", "audit-webhook-config-file"):
                    f[key] = value.startswith("/")
        controllers = re.search(r"Loaded (\d+) (mutating|validating) admission controller.*?order: ([a-zA-Z,]+)", line)
        if controllers and "apiserver" in info:
            names = controllers[3].split(",")
            if len(names) == int(controllers[1]):
                loaded.add(controllers[2])
                info["admission"].extend(names)
    info["complete"] = len(loaded) == 2
    return info


# Fixed metadata queries only. No privileged Pods, runtime socket mounts, config or key dumps.
NODE_CHECK = r"""
set -eu
cd /var/lib/rancher/k3s
metadata() {
  label=$1
  shift
  for file do
    if test -e "$file"; then stat -Lc "$label %a %u %g" "$file"; fi
  done
}
metadata cni agent/etc/cni/net.d/*
metadata proxy agent/kubeproxy.kubeconfig
metadata kubelet agent/kubelet.kubeconfig
metadata clientCA agent/client-ca.crt
metadata kubeletConfig agent/etc/kubelet.conf.d/*
metadata socket /run/k3s/containerd/containerd.sock
if test "$1" = server; then
  test -s server/db/state.db && test ! -d server/db/etcd || exit 2
  metadata admin /etc/rancher/k3s/k3s.yaml server/cred/admin.kubeconfig
  metadata scheduler server/cred/scheduler.kubeconfig
  metadata controller server/cred/controller.kubeconfig
  metadata token server/token
  metadata database server/db/state.db
  metadata parents server server/db
  find server/tls -exec stat -c 'pki %a %u %g' {} \;
  find server/tls -type f -name '*.crt' -exec stat -c 'certificates %a %u %g' {} \;
  find server/tls -type f -name '*.key' -exec stat -c 'keys %a %u %g' {} \;
fi
for key in vm/panic_on_oom vm/overcommit_memory kernel/panic kernel/panic_on_oops; do
  echo "kernel $key $(cat /proc/sys/$key)"
done
awk '$4=="0A" {print "tcp", $2}' /proc/net/tcp /proc/net/tcp6
iptables-save | awk '/KUBE-NWPLCY/ {n++} END {print "chains",n+0}'
"""


def node_info(node, info):
    meta = json.loads(run(*DOCKER, "inspect", "-f",
                          '{"role":{{json (index .Config.Labels "k3d.role")}},'
                          '"privileged":{{.HostConfig.Privileged}},"started":{{json .State.StartedAt}}}', node))
    role = "server" if node == SERVER else "agent"
    if meta["role"] != role:
        raise ValueError("node mismatch")
    meta.update({k: info[k] for k in ("architecture", "kernelVersion", "containerRuntimeVersion", "kubeletVersion")})
    files, kernel, listeners = {}, {}, []
    for line in run(*DOCKER, "exec", node, "sh", "-ec", NODE_CHECK, "inspect", role).splitlines():
        tag, *values = line.split()
        if tag == "chains":
            meta["policyChains"] = int(values[0])
        elif tag == "kernel":
            kernel[values[0]] = int(values[1])
        elif tag == "tcp":
            address, port = values[0].split(":")
            listeners.append((address, int(port, 16)))
        else:
            files.setdefault(tag, []).append(values)
    meta.update(files=files, kernel=kernel)
    metrics = [address for address, port in listeners if port == 10249]
    meta["proxyMetrics"] = ("unknown" if not metrics else "loopback" if all(
        v in ("0100007F", "00000000000000000000000001000000") for v in metrics) else "external")
    k = json.loads(run(*KUBE, "get", "--raw", f"/api/v1/nodes/{node}/proxy/configz"))["kubeletconfig"]
    meta["kubelet"] = dict(anonymousDisabled=k["authentication"]["anonymous"]["enabled"] is False,
                           webhook=k["authorization"]["mode"] == "Webhook",
                           clientCA=k["authentication"]["x509"].get("clientCAFile", "").endswith("/client-ca.crt"),
                           noReadOnlyPort=k.get("readOnlyPort", 0) == 0 and not any(
                               port == 10255 for _, port in listeners),
                           idleBounded=k["streamingConnectionIdleTimeout"] not in ("0s", "0"),
                           idle=k["streamingConnectionIdleTimeout"], iptablesChains=k.get("makeIPTablesUtilChains"),
                           eventQPS=k.get("eventRecordQPS"), servingPair=bool(k.get("tlsCertFile") and k.get("tlsPrivateKeyFile")),
                           pidsBounded=k.get("podPidsLimit", -1) > 0, seccompDefault=k.get("seccompDefault", False),
                           protectKernelDefaults=k.get("protectKernelDefaults", False))
    return meta


def containers(pod):
    p, status = pod["spec"], pod.get("status", {})
    host = {v["name"]: v["hostPath"]["path"] for v in p.get("volumes", []) if "hostPath" in v}
    tokens = {v["name"] for v in p.get("volumes", []) for s in v.get("projected", {}).get("sources", [])
              if "serviceAccountToken" in s}
    for kind in ("container", "initContainer", "ephemeralContainer"):
        states = {s["name"]: s for s in status.get(kind + "Statuses", [])}
        for c in p.get(kind + "s", []):
            state = states.get(c["name"], {})
            s = {**p.get("securityContext", {}), **c.get("securityContext", {})}
            caps = s.get("capabilities", {})
            mounts = c.get("volumeMounts", [])
            uid = state.get("user", {}).get("linux", {}).get("uid")
            paths = {host[m["name"]]: "ro" if m.get("readOnly") else "rw" for m in mounts if m["name"] in host}
            yield dict(pod=name(pod), node=p.get("nodeName"), kind=kind, name=c["name"],
                       account=p.get("serviceAccountName", "default"), tokenMounts=any(m["name"] in tokens for m in mounts),
                       hostPaths=paths, hostPorts=[v["hostPort"] for v in c.get("ports", []) if v.get("hostPort")],
                       hostPID=p.get("hostPID", False), hostIPC=p.get("hostIPC", False), hostNetwork=p.get("hostNetwork", False),
                       image=c["image"], imageID=state.get("imageID"), pinned=bool(re.search(r"@sha256:[a-f0-9]{64}$", c["image"])),
                       uid=uid, root=uid == 0 or (uid is None and s.get("runAsUser") == 0),
                       nonRootRequired=s.get("runAsNonRoot", False), privileged=s.get("privileged", False),
                       escalation=s.get("allowPrivilegeEscalation") is not False,
                       readOnly=s.get("readOnlyRootFilesystem", False), seccomp=s.get("seccompProfile", {}).get("type"),
                       added=caps.get("add", []), dropped=caps.get("drop", []), netRaw="NET_RAW" in caps.get("add", []),
                       secretEnv=any("secretKeyRef" in e.get("valueFrom", {}) for e in c.get("env", [])) or
                       any("secretRef" in e for e in c.get("envFrom", [])),
                       probes=[key for key in ("livenessProbe", "readinessProbe", "startupProbe") if key in c],
                       resources={key: c.get("resources", {}).get(key, {}) for key in ("requests", "limits")})


def risks(rule):
    verbs, resources = set(rule.get("verbs", [])), set(rule.get("resources", []))
    write = bool(verbs & {"*", "create", "patch", "delete", "update", "deletecollection"})
    result = set()
    if any("*" in v for v in [*verbs, *resources, *rule.get("apiGroups", []), *rule.get("nonResourceURLs", [])]):
        result.add("wildcard")
    if verbs & {"*", "bind", "escalate", "impersonate"}:
        result.add("delegation")
    for tag, names in {"secrets": "secrets", "pods": "pods deployments statefulsets daemonsets replicasets jobs cronjobs",
                       "rbac": "roles rolebindings clusterroles clusterrolebindings", "volumes": "persistentvolumes",
                       "tokens": "serviceaccounts/token", "csr": "certificatesigningrequests/approval signers",
                       "webhooks": "validatingwebhookconfigurations mutatingwebhookconfigurations",
                       "nodeProxy": "nodes/proxy", "interactive": "pods/exec pods/attach pods/ephemeralcontainers"}.items():
        if (write or tag in ("secrets", "nodeProxy", "interactive", "csr")) and (
                "*" in resources or any(r == n or r == "*/" + n.split("/")[-1] or r == n.split("/")[0] + "/*"
                                        for r in resources for n in names.split())):
            result.add(tag)
    return sorted(result)


def rbac():
    roles = {}
    for obj in get("roles,clusterroles"):
        rules = []
        for rule in obj.get("rules") or []:
            tags = risks(rule)
            if tags:
                rules.append(dict(categories=tags, **{k: rule[k] for k in
                                  ("verbs", "apiGroups", "resources", "resourceNames", "nonResourceURLs") if k in rule}))
        roles[name(obj)] = rules
    bindings = {}
    for b in get("rolebindings,clusterrolebindings"):
        ref = b["roleRef"]
        role = (b["metadata"]["namespace"] if ref["kind"] == "Role" else "-") + "/" + ref["name"]
        subjects = [s["kind"] + "/" + s.get("namespace", "-") + "/" + s["name"] for s in b.get("subjects", [])]
        bindings[name(b)] = dict(role=role, subjects=subjects, clusterAdmin=role == "-/cluster-admin",
                                 resolved=role in roles,
                                 review=sorted({tag for r in roles.get(role, []) for tag in r["categories"]}))
    rc, reviews = run("make", "-s", "rbac-audit", required=False)
    decisions = re.findall(r"^(?:yes|no) [\w-]+/[\w-]+ in [\w-]+: [\w. /=-]+$", reviews, re.M)
    return dict(roles=roles, bindings=bindings, serviceAccounts={name(s): s.get("automountServiceAccountToken")
                for s in get("sa")}, expectedAccess=rc == 0 and bool(decisions), decisions=decisions,
                masters="system:masters" in json.loads(run(*KUBE, "auth", "whoami", "-o", "json"))["status"]["userInfo"]["groups"])


def matches(selector, labels):
    if any(labels.get(k) != v for k, v in selector.get("matchLabels", {}).items()):
        return False
    for term in selector.get("matchExpressions", []):
        key, op, values = term["key"], term["operator"], term.get("values", [])
        if not {"In": labels.get(key) in values, "NotIn": labels.get(key) not in values,
                "Exists": key in labels, "DoesNotExist": key not in labels}[op]:
            return False
    return True


def endpoint(service, path):
    return json.loads(run("curl", "-q", "--noproxy", "*", "--max-time", "15", "--cacert",
                          str(BASE / "project2027-ca.crt"), "--netrc-file", str(BASE / "monitoring/netrc"),
                          "-fsS", "https://" + service + ".localhost:8443" + path))


def network(pods):
    policies = {name(o): o["spec"] for o in get("networkpolicies")}
    selected = {}
    for p in pods:
        selected[name(p)] = sorted({direction for key, spec in policies.items()
                                   if key.startswith(p["metadata"]["namespace"] + "/") and
                                   matches(spec["podSelector"], p["metadata"].get("labels", {}))
                                   for direction in spec["policyTypes"]})
    # Existing runbook's fresh connection controls. Never treat a failed kubectl exec or DNS as isolation.
    client = [*KUBE, "-n", "platform-lab", "exec", "deploy/nginx", "--", "curl", "-q", "-s", "--noproxy",
              "*", "--connect-timeout", "3", "--max-time", "6", "-o", "/dev/null", "-w", "%{http_code}"]
    ok = run(*client, "http://nginx.platform-lab.svc/", required=False)
    denied = run(*client, "http://monitoring-grafana.monitoring.svc/api/health", required=False, merged=True)
    dns = run(*KUBE, "-n", "platform-lab", "exec", "deploy/nginx", "--", "nslookup",
              "monitoring-grafana.monitoring.svc.cluster.local.", required=False)[0] == 0
    backend = any(x["metadata"]["namespace"] == "monitoring" and
                  x["metadata"]["labels"].get("kubernetes.io/service-name") == "monitoring-grafana"
                  and any(e["conditions"].get("ready") for e in x.get("endpoints", []))
                  for x in get("endpointslices"))
    test = "inconclusive"
    if denied[0] == 0:
        test = "reachable"
    elif (ok == (0, "200") and dns and backend and denied[0] in (7, 28)
          and denied[1].startswith("000") and endpoint("grafana", "/api/health").get("database") == "ok"):
        test = "isolated"
    return dict(policies=policies, selected=selected, test=test, dns=dns, backendReady=backend,
                nginxHTTP=ok == (0, "200"), services={name(o): o["spec"]["type"] for o in get("services")},
                tlsIngress={name(o): bool(o["spec"].get("tls")) for o in get("ingress")})


def governance():
    controllers = {}
    for o in get("deploy,sts,ds,job,cronjob"):
        spec, status = o["spec"], o.get("status", {})
        controllers[name(o)] = dict(kind=o["kind"], desired=spec.get("replicas", status.get("desiredNumberScheduled")),
                                    ready=status.get("readyReplicas", status.get("numberReady", 0)),
                                    strategy=spec.get("strategy", spec.get("updateStrategy")))
    volumes = {}
    for o in get("pv"):
        s = o["spec"]
        local = s.get("local", {}).get("path", "")
        terms = s.get("nodeAffinity", {}).get("required", {}).get("nodeSelectorTerms", [])
        nodes = [v for t in terms for e in t["matchExpressions"] if e["key"] == "kubernetes.io/hostname"
                 for v in e.get("values", [])]
        v = dict(local=bool(local), nodes=nodes, phase=o["status"]["phase"], capacity=s["capacity"]["storage"],
                 storageClass=s.get("storageClassName"), reclaim=s["persistentVolumeReclaimPolicy"])
        if len(nodes) == 1 and nodes[0] in NODES and re.fullmatch("/var/lib/rancher/k3s/storage/pvc-[a-z0-9_-]+", local):
            v["ownerMode"] = run(*DOCKER, "exec", nodes[0], "stat", "-c", "%u:%g %a", "--", local).strip()
        claim = s.get("claimRef", {})
        volumes[claim.get("namespace", "-") + "/" + claim.get("name", o["metadata"]["name"])] = v
    return dict(controllers=controllers, volumes=volumes,
                policies={r: {name(o): {k: o["spec"][k] for k in keys if k in o["spec"]} for o in get(r)}
                          for r, keys in {"resourcequota": ("hard",), "limitrange": ("limits",),
                                          "pdb": ("minAvailable", "maxUnavailable"),
                                          "hpa": ("minReplicas", "maxReplicas")}.items()},
                classes={o["metadata"]["name"]: o["provisioner"] for o in get("storageclass")},
                applications={name(o): [o["status"]["sync"]["status"], o["status"]["health"]["status"]]
                              for o in get("applications.argoproj.io")},
                nodeUsage=[line.split()[:5] for line in run(*KUBE, "top", "nodes", "--no-headers").splitlines()])


def security_signals():
    # Query counts only. Idle detection rules and missing telemetry are different states.
    queries = {
        "kernelEvents5m": ("prometheus", 'sum(increase(falcosecurity_scap_n_evts_total{sensor="falco-pilot"}[5m]))'),
        "kernelDrops5m": ("prometheus", 'sum(increase(falcosecurity_scap_n_drops_total{sensor="falco-pilot"}[5m]))'),
        "nginxNotices1h": ("grafana", 'sum(count_over_time({cluster="project2027",source="falco"} '
                           '|= "Project Nginx identity utility" |= "scope=platform-lab" |= "workload=nginx-" [1h])) or vector(0)')
    }
    result = {}
    for key, (service, expr) in queries.items():
        path = "/api/datasources/proxy/uid/loki/loki" if service == "grafana" else ""
        result[key] = None
        try:
            reply = endpoint(service, path + "/api/v1/query?query=" + quote(expr, safe=""))
            if reply["status"] == "success":
                sample, = reply["data"]["result"]
                value = float(sample["value"][1])
                if 0 <= value < float("inf"):
                    result[key] = value
        except (subprocess.SubprocessError, KeyError, IndexError, TypeError, ValueError, RuntimeError):
            # Missing samples, transport errors and invalid series must never become zero drops.
            continue
    return result


def monitoring():
    checks = {}
    for target in ("monitoring-targets", "logging-status", "tracing-status", "verify-https",
                   "audit-status", "security-status"):
        checks[target] = run("make", "-s", target, required=False)[0] == 0
    targets = endpoint("prometheus", "/api/v1/targets?state=active")["data"]["activeTargets"]
    alerts = endpoint("alertmanager", "/api/v2/alerts")
    cfg = endpoint("alertmanager", "/api/v2/status")["config"]["original"]
    return dict(checks=checks, security=security_signals(), targets=Counter(x["health"] for x in targets),
                dashboards=len(endpoint("grafana", "/api/search?type=dash-db")),
                routes=len(re.findall(r"(?m)^\s*(?:- )?receiver:", cfg)),
                integrations=len(re.findall(r"(?m)^\s*[\w]+_configs:", cfg)),
                heartbeat=any(a["labels"].get("alertname") == "Watchdog" and
                              any(r["name"] == "heartbeat" for r in a["receivers"]) for a in alerts),
                firing=Counter(a["labels"].get("severity", "unknown") for a in alerts),
                certificates={name(o): any(c["type"] == "Ready" and c["status"] == "True"
                                           for c in o["status"]["conditions"]) for o in get("certificates.cert-manager.io")})


def recovery():
    status = BASE / "backups/status.json"
    data = json.loads(status.read_text()) if status.is_file() else {}
    timestamps = {k: v for k, v in data.items() if type(v) in (int, float) and k in (
        "last_success_timestamp_seconds", "last_verify_timestamp_seconds", "last_restore_test_timestamp_seconds",
        "last_failure_timestamp_seconds", "last_restore_failure_timestamp_seconds", "last_verify_failure_timestamp_seconds")}
    # Listing verifies Keychain and repository access without publishing updated metrics to the nodes.
    rc, raw = run("make", "-s", "backup-list", required=False)
    snapshots = [json.loads(line) for line in raw.splitlines() if line.startswith("{") and '"snapshot"' in line] if not rc else []
    job = "dev.project2027.backup"
    loaded = run("launchctl", "print", f"gui/{os.getuid()}/{job}", required=False)[0] == 0
    return dict(timestamps=timestamps, snapshots=len(snapshots), accessible=not rc,
                lastCreated=snapshots[-1]["created"] if snapshots else None,
                plist=(Path.home() / "Library/LaunchAgents" / (job + ".plist")).is_file(), loaded=loaded)


def scan():
    path = ROOT / ".local/security.json"
    if not path.is_file():
        return {"available": False}
    data = json.loads(path.read_text())
    critical = Counter()
    high = 0
    for r in data["reports"]:
        for v in r["vulnerabilities"]:
            if v["Severity"] == "CRITICAL":
                critical[r["ref"].split("@")[0]] += 1
            high += v["Severity"] == "HIGH"
    return dict(available=True, created=data["created"], database=data["database"]["UpdatedAt"],
                critical=critical, high=high, blocked=len(data["blocked"]), scanner=data["version"],
                images=sum("@sha256:" in r["ref"] for r in data["reports"]),
                digests=[r["ref"].split("@")[-1] for r in data["reports"] if "@sha256:" in r["ref"]])


def collect():
    global PHASE
    PHASE = "dedicated lab identity"
    run("make", "-s", "status")
    config = json.loads(run(*KUBE, "config", "view", "--minify", "-o", "json"))
    version = json.loads(run(*KUBE, "version", "-o", "json"))["serverVersion"]["gitVersion"]
    nodes = {n["metadata"]["name"]: n["status"]["nodeInfo"] for n in get("nodes")}
    if (config["clusters"][0]["cluster"]["server"] != "https://127.0.0.1:6445" or set(nodes) != set(NODES)
            or not re.fullmatch(r"v1\.3[4-7]\.\d+\+k3s\d+", version)
            or any(n["architecture"] != "arm64" or n["operatingSystem"] != "linux" or
                   n["kubeletVersion"] != version for n in nodes.values())):
        raise ValueError("review guide applicability")
    PHASE = "node metadata and kubelet configz"
    ports = json.loads(run(*DOCKER, "inspect", "-f", "{{json .NetworkSettings.Ports}}", "k3d-project2027-serverlb"))
    meta = {n: node_info(n, nodes[n]) for n in NODES}
    flags = startup(run(*DOCKER, "logs", "--tail", "20000", "--since", meta[SERVER]["started"], SERVER, merged=True))
    encryption = run(*DOCKER, "exec", SERVER, "k3s", "secrets-encrypt", "status")
    state = re.search(r"Encryption Status: (Disabled|Enabled)", encryption)
    memory = run("colima", "ssh", "--profile", "project2027", "--", "sh", "-ec",
                 "nproc; grep -E '^(MemTotal|MemAvailable):' /proc/meminfo; "
                 "if test -d /proc; then grep -lx falco /proc/[0-9]*/comm 2>/dev/null | wc -l; fi").splitlines()
    d = dict(timestamp=datetime.now(timezone.utc).isoformat(), git=run("git", "rev-parse", "HEAD").strip(),
             published={target: [b["HostPort"] if b["HostIp"] == "127.0.0.1" else "review exposure"
                                 for b in bindings] for target, bindings in ports.items() if bindings},
             localChanges=bool(run("git", "status", "--porcelain")), version=version, nodes=meta, startup=flags,
             vm=dict(cpus=int(memory[0]), totalKi=int(memory[1].split()[1]), availableKi=int(memory[2].split()[1]),
                     falcoProcesses=int(memory[3])), datastore="SQLite", encryption=state[1].lower() if state else "unknown")
    PHASE = "admission and workload inventory"
    d["psa"] = {o["metadata"]["name"]: o["metadata"].get("labels", {}).get("pod-security.kubernetes.io/enforce")
                for o in get("namespaces")}
    d["admission"] = {r: [name(o) for o in get(r)] for r in
                      ("mutatingwebhookconfigurations", "validatingwebhookconfigurations", "validatingadmissionpolicies")}
    d["bindings"] = {name(o): o["spec"]["validationActions"] for o in get("validatingadmissionpolicybindings")}
    pods = [o for o in get("pods") if o["status"]["phase"] not in ("Succeeded", "Failed")]
    d["containers"] = [c for p in pods for c in containers(p)]
    if not d["containers"]:
        raise ValueError("empty inventory")
    for phase, check in [("network", lambda: network(pods)), ("governance", governance), ("rbac", rbac),
                         ("monitoring", monitoring), ("recovery", recovery), ("trivy", scan), ("cis", lambda: cis.assess(d))]:
        PHASE = phase
        d[phase] = check()
    return d


def findings(d):
    issues = []

    def add(priority, severity, area, evidence, action):
        issues.append(dict(priority=priority, severity=severity, area=area, evidence=evidence, action=action))

    t, b, m = d["trivy"], d["recovery"], d["monitoring"]
    if t["available"]:
        for image, count in t["critical"].items():
            add(0, "Critical", "Image review", f"{image} has {count} critical package matches.",
                "Block production. Confirm platform applicability, obtain vendor fixes or documented security disposition, "
                "rescan exact ARM64 digests and test rollback before approving an upgrade.")
        age = time.time() - datetime.fromisoformat(t["database"].replace("Z", "+00:00")).timestamp()
        if not -300 <= age <= 48 * 3600 or t["blocked"]:
            add(0, "High", "Scan gate", "Expired intelligence or blocked targets.", "Refresh and resolve the scan gate.")
    else:
        add(0, "High", "Scan gap", "No local scan report.", "Run make validate-security and reassess.")
    if d["encryption"] != "enabled":
        add(0, "High", "Datastore", "Secret encryption " + d["encryption"] + ". SQLite contains cluster authority.",
            "Protect node and VM administration. First extend recovery capture for encryption keys and rotation state. "
            "Approve downtime for K3s configuration and restart, then verify rewrite and an isolated restore.")
    if not d["rbac"]["expectedAccess"]:
        add(0, "High", "Authorization regression", "Access matrix incomplete or unexpected.",
            "Investigate make rbac-audit with the original operator identity. Do not widen grants.")
    if any("review exposure" in group for group in d.get("published", {}).values()):
        add(0, "Critical", "Port exposure", "Unexpected Docker publication outside loopback.",
            "Stop promotion and review the host boundary with the platform owner.")
    if any(c["privileged"] or c["hostPID"] or c["hostIPC"] for c in d["containers"]):
        add(0, "High", "Host privilege", "Unexpected privileged mode or shared PID/IPC namespace.",
            "Identify its owner and review the exception before further rollout.")
    add(0, "High", "Recovery", f"{b['snapshots']} listed snapshots. Scheduled job loaded = {b['loaded']}. "
        "Independent escrow and complete reconstruction unverified.",
        "Approve an independent immutable copy and separate credential custody, then a daily job and a timed isolated rebuild. "
        "Retain manual backup after changes. Test key recovery before accepting any rotation.")
    add(0, "High", "Availability", "One server and one VM failure domain. Local volumes depend on original nodes.",
        "Use independent capacity, redundant control plane, supported replicated storage and tested failover before production.")
    api = d["startup"].get("apiserver", {})
    if not m["checks"].get("audit-status"):
        add(1, "High", "API audit", "Protected local audit configuration and body-free sample unverified.",
            "Check make audit-status, volumes and policy integrity. Obtain approval before a server restart.")
    elif not (api.get("audit-policy-file") and api.get("audit-log-path")):
        add(1, "High", "API audit", "Local files verified but current launch evidence incomplete.",
            "Check retained startup evidence. Do not restart solely to recover log history.")
    else:
        add(1, "Medium", "Audit retention", "Bounded local files share the VM failure domain.",
            "Review the actual limits below. Establish protected independent retention and test loss detection.")
    signals = m.get("security", {})
    if not m["checks"].get("security-status"):
        add(1, "High", "Security pipeline", "The deployed pilot, streams, dashboard or rule checks did not pass.",
            "Run make security-status and investigate both sources before relying on detections.")
    if (d["vm"]["falcoProcesses"] != 1 or not signals.get("kernelEvents5m") or signals.get("kernelDrops5m") != 0):
        add(1, "High", "Runtime detection", "Unexpected process count, missing kernel activity or possible drops.",
            "Review the pilot, kernel counters and collection pressure. Do not add a second shared-kernel sensor.")
    sensors = [c for c in d["containers"] if c["account"] in ("falco-pilot", "audit-reader")
               and c["pod"].startswith("logging/")]
    if sensors:
        add(1, "High", "Sensor access", "The pilot uses node runtime authority and a root-only audit reader.",
            "Review the socket, BPF capabilities and controller writers. One agent cannot prove cluster coverage. "
            "Validate attribution and tracepoint support before any expansion.")
        if (sorted(c["account"] for c in sensors) != ["audit-reader", "falco-pilot"] or
                any(c["tokenMounts"] or c["escalation"] or not c["readOnly"] or c["hostNetwork"]
                    or c["seccomp"] != "RuntimeDefault" for c in sensors)):
            add(0, "High", "Sensor drift", "Unexpected process count or security settings on a pilot account.",
                "Review live Pod overrides, admission and the owning DaemonSet. Preserve evidence before rollback.")
        if t["available"] and any(not c["pinned"] or c["image"].split("@")[-1] not in t["digests"] for c in sensors):
            add(0, "High", "Sensor scan gap", "A running pilot image reference lacks a matching scanned digest.",
                "Compare the deployed and declared pins. Refresh make validate-security before relying on scan results.")
    if not m["integrations"] or not m["heartbeat"]:
        add(1, "High", "Paging", f"Heartbeat routed = {m['heartbeat']}. Receiver integrations = {m['integrations']}.",
            "Approve an independent receiver. Test delivery, acknowledgement and loss of the monitoring stack.")
    if any(not ok for key, ok in m["checks"].items() if key not in ("audit-status", "security-status")):
        add(1, "High", "Health", "One or more monitoring checks failed.", "Rerun the failed targets and inspect data freshness.")
    if d["network"]["test"] != "isolated":
        add(1, "High", "Ingress isolation", d["network"]["test"], "Recheck DNS, backends, rules and the documented negative control.")
    readers = [line.split()[1] for line in d["rbac"]["decisions"] if line.startswith("yes ") and "list secrets" in line]
    add(1, "High", "Trust boundaries", "Confirmed Secret list access in reviewed scopes for " + ", ".join(readers) + ".",
        "Prove independent recovery access before narrowing grants. Scope controller watches and RBAC together, "
        "separate signing authority and review indirect access through workload creation.")
    unisolated = sorted({pod.split("/")[0] for pod, directions in d["network"]["selected"].items() if not directions})
    add(1, "High", "Segmentation", "Pods without ingress or egress selection in " + ", ".join(unisolated) + ".",
        "Stage default deny with verified DNS, ingress, API, Git, telemetry and webhook exceptions. "
        "Require approval and rollback tests before enforcement.")
    if not d["network"]["tlsIngress"].get("platform-lab/nginx"):
        add(1, "Medium", "Ingress TLS", "No TLS declaration on the lab application ingress.",
            "Keep it on loopback and test TLS, trust and redirects before any wider access.")
    add(1, "High", "Provenance", "No verified end-to-end signature enforcement evidence.",
        "Require trusted issuer and identity per artifact, test approved exceptions and recovery images in audit mode first.")
    add(1, "High", "Local storage", "Review PV directory permissions and Delete reclaim policies below.",
        "Prove writer identity, stage a copy, restrict access according to workload needs and test rollback. "
        "Never recursively change permissions on active volumes.")
    add(2, "Medium", "Workload and node controls", "Review the container exceptions and CIS failures below.",
        "Separate host agents, constrain mounts, test PID bounds and seccomp before changing defaults. "
        "Approve node restarts separately. Never apply host sysctls across k3d nodes independently.")
    add(2, "Medium", "Capacity", "One instantaneous VM sample cannot establish headroom.",
        "Measure peak demand and rollout surge. Add budgets, spread and scaling only where replica count and storage permit.")
    return issues


def report(d):
    m, g, b, r, t = (d[k] for k in ("monitoring", "governance", "recovery", "rbac", "trivy"))
    cs = d["containers"]
    active = [c for c in cs if c["kind"] == "container"]
    vm = d["vm"]
    node = d["nodes"][SERVER]

    def summary(mapping):
        def label(value):
            if isinstance(value, list):
                return ", ".join(str(v) for v in value) or "none"
            if isinstance(value, bool):
                return "yes" if value else "no"
            return str(value) if value is not None else "unset"
        return " · ".join(f"{key} {label(value)}" for key, value in mapping.items())

    enforcement = {k: v for k, v in d["psa"].items() if v}
    kyverno = any("kyverno" in x.lower() for names in d["admission"].values() for x in names)
    nginx = [c for c in active if c["pod"].startswith("platform-lab/nginx-")]
    lines = [
        "# project2027 production readiness • private",
        "", d["timestamp"] + " UTC · Git " + d["git"] + " · local changes " + str(d["localChanges"]),
        "", "**" + d["decision"] + "**. Use only with disposable lab data and trusted operators. "
        "P0 blocks promotion. P1 needs closure before onboarding sensitive workloads. P2 needs a tested plan. "
        "Scan matches indicate packages requiring review. Exploitability was not tested.",
        "", "## Remediation order and approval boundaries", ""]
    for issue in d["findings"]:
        lines.append("- **P{priority} · {severity} · {area}** — {evidence} {action}".format(**issue))
    lines.extend([
        "", "Changes to live access, deployments, network enforcement, keys, scheduling, outages or recovery need separate approval. "
        "Preserve GitOps ownership, pre-change access, tested backups and the previous configuration. "
        "Stop on failed readiness or authorization checks and revert through the original owner.",
        "", "## Architecture and evidence", "",
        f"- {d['version']} · {node['architecture']} · kernel {node['kernelVersion']} · {node['containerRuntimeVersion']}. "
        f"One K3s server and two agents share {vm['cpus']} CPUs and {vm['totalKi']//1024} MiB. "
        f"{vm['availableKi']//1024} MiB available. Count this capacity once.",
        f"- Proxy ports (host numbers indicate loopback) {summary(d['published'])}. SQLite parent modes "
        f"{', '.join(x[0] for x in node['files'].get('parents', []))}. Database mode "
        f"{', '.join(x[0] for x in node['files'].get('database', []))}. "
        "Directory traversal restrictions matter. Node root remains trusted.",
        f"- API modes {d['startup'].get('apiserver', {}).get('authorization-mode','unknown')}. "
        f"Policy bindings {summary(d['bindings'])}. PSA enforce {summary(enforcement)}. "
        f"Kyverno admission names observed = {kyverno}. "
        "Admission inventory is separate from tested rejection. Review image signatures independently of digest pins.",
        f"- {len(r['serviceAccounts'])} ServiceAccounts. {len(r['decisions'])} effective reviews captured, "
        f"expectations met = {r['expectedAccess']}. Operator in system:masters = {r['masters']}.",
        f"- {len(d['network']['policies'])} NetworkPolicies. Nginx service HTTP 200 = {d['network']['nginxHTTP']}. "
        f"Grafana DNS = {d['network']['dns']}. Direct Nginx to Grafana = {d['network']['test']}. "
        "One path only. See the communication matrix for DNS TCP/UDP 53, Traefik, webhook, Git and API egress, "
        "Alloy to Loki/Tempo, Prometheus scrapes and Grafana queries. SQLite is local to the writers.",
        f"- {len(g['applications'])} Argo CD applications, "
        f"{sum(v == ['Synced','Healthy'] for v in g['applications'].values())} synced and healthy. "
        f"Scrapes {summary(m['targets'])}. Dashboards {m['dashboards']}. Checks {summary(m['checks'])}. "
        f"Alertmanager routes {m['routes']}, heartbeat {m['heartbeat']}, active severities {summary(m['firing']) or 'none'}. "
        "Log and trace checks require recent ingestion. Dashboard count does not validate every query.",
        f"- Audit launch limits {summary({k: v for k, v in d['startup'].get('apiserver', {}).items() if k.startswith('audit-log-max')}) or 'unknown'}. "
        "The local audit check samples protected metadata. The security check also requires manual Argo ownership, "
        "reviewed DaemonSet privileges, both scrapes, fresh audit and heartbeat records, dashboard queries matching Git "
        "and healthy evaluations from both rule engines.",
        f"- Falco processes {vm['falcoProcesses']}. {summary(m['security'])}. "
        "Kernel counts are five-minute estimates. Unset means unavailable. A heartbeat is independent of detections. "
        "The notice count covers attributed Nginx identity events in the last hour. Zero may mean an idle workload. "
        "This run performs no detection or notification drill. See docs/runbooks/security-events.md for test evidence.",
        f"- Restic on the same Mac outside Colima. Repository listing succeeded = {b['accessible']}. "
        f"Latest snapshot {b['lastCreated']}. The login job is loaded = {b['loaded']}. "
        "The host records the last isolated test independently of snapshot identity. "
        "See the verification record in docs/runbooks/disaster-recovery.md for measured capture and isolated tests. "
        "Live controller key import and node registration remain unverified. "
        "Capture covers the server database and token, node identities, sealing keys, CA material and Grafana. "
        "Historical Prometheus, Loki, Tempo and raw audit logs are excluded. Rebuild server audit configuration from Git. "
        "No bounded manual RPO or measured full RTO. "
        "Daily target 24 hours and rebuild target four hours require a separate drill.",
        *[f"- {key.removesuffix('_timestamp_seconds').replace('_', ' ')} · "
          + datetime.fromtimestamp(value, timezone.utc).isoformat() for key, value in sorted(b["timestamps"].items()) if value],
        "", "## CI and supply chain", "",
        "Gitleaks checks source history in CI. Trivy checks declared sources and images. "
        "A passing gate can exclude unmanaged images and findings without fixes. "
        "Cosign used for a tool checksum does not prove deployment signatures. "
        "Review webhook and policy inventory for enforcement. Local scan metadata follows.",
        "", (f"Trivy {t['scanner']} ran at {t['created']} using data from {t['database']}. "
             f"{t['images']} images, {sum(t['critical'].values())} critical and {t['high']} high occurrences, "
             f"{t['blocked']} blocked targets." if t["available"] else "Local scan unavailable."),
        f"Active standard containers with digest pins {sum(c['pinned'] for c in active)}/{len(active)}. "
        f"Exact imageID digest matches {sum((c['imageID'] or '').split('@')[-1] in t.get('digests', []) for c in active)}. "
        "Resolve index versus platform digests before inferring drift.",
        "", "## Identity and node access", ""])
    for key in ("roles", "bindings"):
        total = len(r[key])
        cluster = sum(k.startswith("-/") for k in r[key])
        lines.append(f"- {key.capitalize()} — {cluster} cluster and {total-cluster} namespaced.")
    for key, binding in r["bindings"].items():
        if binding["clusterAdmin"]:
            lines.append(f"- Admin assignment {key} → {', '.join(binding['subjects'])}")
    lines.extend([
        "- Roles containing wildcards — " + ", ".join(k for k, rules in r["roles"].items()
                                                    if any("wildcard" in rule["categories"] for rule in rules)),
        "- Review cluster Secret grants — " + ", ".join(k for k, v in r["bindings"].items()
                                                      if k.startswith("-/") and "secrets" in v["review"]),
        "- Inspect the JSON for resourceNames, verbs, subjects, token mounts and positive access decisions. "
        "A rule alone is not effective access. List and watch can disclose Secret data.",
        "", "## Exceptions and reliability", "",
        "Review ServiceLB forwarding and host ports, local-path writes, DNS capabilities, Alloy positions and logs, "
        "node-exporter read-only root access and host networking. A root mount exposes node paths even if no socket "
        "is mounted directly. A read-only mount alone does not establish socket access control. "
        "Retain monitoring, controller and delegated authorization tokens only for consumers that need them.",
        "", f"Standard containers {len(active)}, observed UID 0 {sum(c['uid']==0 for c in active)}, "
        f"privileged {sum(c['privileged'] for c in active)}, writable root {sum(not c['readOnly'] for c in active)}, "
        f"without explicit escalation denial {sum(c['escalation'] for c in active)}, "
        f"without readiness {sum('readinessProbe' not in c['probes'] for c in active)}, "
        f"missing CPU or memory requests or limits {sum(any(not {'cpu','memory'} <= set(v) for v in c['resources'].values()) for c in active)}.",
        "", "Replica status, node placement and budgets are point-in-time evidence. "
        "One replica or node-affine storage limits disruption tolerance. HPA cannot replace spare capacity.",
        "", "Nginx placement — " + ", ".join(sorted({c['node'] or 'pending' for c in nginx})) + ". "
        "Placement on separate nodes still shares the VM.",
        "", summary({k: list(v) for k, v in g["policies"].items()}), "",
        "| Controller | Ready / desired | Update |", "|---|---|---|"])
    for key, item in sorted(g["controllers"].items()):
        if item["desired"] is not None:
            update = item["strategy"] or {}
            params = ", ".join(f"{k}={v}" for k, v in update.get("rollingUpdate", {}).items())
            lines.append(f"| {key} | {item['ready']} / {item['desired']} | {update.get('type', 'Review')} {params} |")
    lines.extend(["", "| Claim | Capacity | Node | Access (UID:GID mode) | Reclaim |", "|---|---|---|---|---|"])
    for key, v in g["volumes"].items():
        lines.append(f"| {key} | {v['capacity']} | {', '.join(v['nodes'])} | {v.get('ownerMode','unknown')} | {v['reclaim']} |")
    lines += ["", "## K3s CIS 2.0", "", summary(d["cis"]["counts"]),
              "", "K3s self-assessment crosswalk. No kube-bench execution or certification. "
              "WARN requires manual or missing evidence review. NA records architectural exclusions. "
              "PASS is limited to the named check. See readiness.json for details and the checkout runbooks for recovery.",
              "", "| Control | Result | Check or review |", "|---|---|---|"]
    for key, v in d["cis"]["controls"].items():
        lines.append(f"| {key} | {v['status']} | {v['evidence']} |")
    return "\n".join(lines) + "\n"


def publish(data, base):
    folder = base / "assessments"
    for directory in (base, folder):
        if directory == folder:
            directory.mkdir(mode=0o700, exist_ok=True)
        if (directory.resolve() != directory or directory.stat().st_uid != os.getuid()
                or directory.stat().st_mode & 0o077 or not directory.is_dir()):
            raise PermissionError("unsafe directory")
    path = Path(tempfile.mkdtemp(prefix="review-", dir=folder))
    # Only announce complete runs. No overwrite, public artifacts or stable symlink.
    for filename, payload in [("readiness.json", json.dumps(data, indent=2)), ("report.md", report(data))]:
        with (path / filename).open("x") as output:
            os.fchmod(output.fileno(), 0o600)
            output.write(payload)
    return path.name


if __name__ == "__main__":
    os.umask(0o077)
    try:
        for key in list(os.environ):
            if key.startswith(("DOCKER_", "COLIMA_", "KUBECONFIG")):
                del os.environ[key]
        if os.environ.get("CI") or "FileVault is On" not in run("/usr/bin/fdesetup", "status"):
            raise PermissionError("local FileVault host required")
        data = collect()
        PHASE = "private report"
        data["findings"] = findings(data)
        data["decision"] = "NO-GO" if any(x["priority"] == 0 for x in data["findings"]) else "REVIEW REQUIRED"
        print("Private assessment completed in ~/.config/project2027/assessments/" + publish(data, BASE))
    except Exception as error:
        sys.exit(f"Assessment incomplete during {PHASE} ({type(error).__name__}). See security-basics.md.")
