"""K3s CIS 2.0 guide crosswalk. Keep missing evidence visible, including manual reviews."""
from collections import Counter

GUIDE = "https://docs.k3s.io/security/self-assessment-2.0"
GROUPS = {"1.1": 21, "1.2": 30, "1.3": 7, "1.4": 2, "2": 7, "4.1": 10,
          "4.2": 14, "4.3": 1, "5.1": 13, "5.2": 12, "5.3": 2, "5.4": 2, "5.5": 1, "5.6": 4}


def assess(d):
    results = {}

    def record(key, evidence, result="WARN"):
        if key in results:
            raise ValueError("duplicate control")
        if not isinstance(result, str):
            result = "PASS" if result else "FAIL"
        results[key] = dict(status=result, evidence=evidence)

    def group(prefix, numbers, reason):
        for i in numbers:
            record(f"{prefix}.{i}", reason, "NA")

    group("1.1", range(1, 9), "Embedded components without static Pod manifests")
    group("1.1", [11, 12], "SQLite datastore")
    group("1.2", [23, 26], "Local Kine with SQLite, no external etcd TLS")
    group("2", range(1, 8), "No etcd member or peer transport")
    group("4.1", [1, 2], "K3s starts kubelet without a systemd unit")
    nodes = sorted(d["nodes"].values(), key=lambda n: n["role"] != "server")

    def files(key, name, ceiling=None, server=False):
        sets = [node["files"].get(name, []) for node in ([nodes[0]] if server else nodes)]
        label = name + (f" maximum {ceiling:o}" if ceiling else " root ownership")
        if not all(sets):
            record(key, label + " missing metadata")
            return
        record(key, label, all((int(mode, 8) & ~ceiling == 0 if ceiling else uid == gid == "0")
                               for group in sets for mode, uid, gid in group))

    for prefix, first, name in [("1.1", 9, "cni"), ("1.1", 13, "admin"), ("1.1", 15, "scheduler"),
                                ("1.1", 17, "controller"), ("4.1", 3, "proxy"), ("4.1", 5, "kubelet"),
                                ("4.1", 7, "clientCA"), ("4.1", 9, "kubeletConfig")]:
        for offset, ceiling in enumerate((0o600, None)):
            files(f"{prefix}.{first + offset}", name, ceiling, name in ("admin", "scheduler", "controller"))
    files("1.1.19", "pki", server=True)
    files("1.1.20", "certificates", 0o644, True)
    files("1.1.21", "keys", 0o600, True)

    flags = d["startup"]
    api = flags.get("apiserver", {})
    auth = api.get("authorization-mode", "").split(",")
    plugins = flags.get("admission", [])
    for i, field, expected in [(1, "anonymous-auth", "false"), (15, "profiling", "false"),
                               (21, "service-account-lookup", "true"),
                               (30, "service-account-extend-token-expiration", "false")]:
        record(f"1.2.{i}", field + " = " + api.get(field, "implicit, review default"),
               api[field] == expected if field in api else "WARN")
    record("1.2.2", "No static token file", "token-auth-file" not in api if api else "WARN")
    for i, plugin in [(3, "DenyServiceExternalIPs"), (9, "EventRateLimit"), (10, "AlwaysAdmit"),
                      (11, "AlwaysPullImages"), (12, "ServiceAccount"), (13, "NamespaceLifecycle"),
                      (14, "NodeRestriction")]:
        record(f"1.2.{i}", plugin + (" observed" if plugin in plugins else " not observed"),
               ((plugin in plugins) == (i != 10)) if flags.get("complete") else "WARN")
    for i, fields in [(4, "kubelet-client-certificate kubelet-client-key"), (5, "kubelet-certificate-authority"),
                      (22, "service-account-key-file"), (24, "tls-cert-file tls-private-key-file"),
                      (25, "client-ca-file")]:
        record(f"1.2.{i}", "Configured " + fields, all(api.get(k) for k in fields.split()) if api else "WARN")
    for i, mode in enumerate(("AlwaysAllow", "Node", "RBAC"), 6):
        record(f"1.2.{i}", f"Authorization modes {auth}", (mode in auth) == (i != 6) if auth[0] else "WARN")
    missing = bool(api) and not api.get("audit-log-path")
    protected = d.get("monitoring", {}).get("checks", {}).get("audit-status")
    configured = bool(api.get("audit-log-path") and api.get("audit-policy-file"))
    record("1.2.16", f"File sink and policy observed = {configured if api else 'unknown'}, protected sample = {protected}",
           "FAIL" if missing or protected is False else "PASS" if configured and protected else "WARN")
    # These manual guide values are review references, not deployment defaults.
    for i, (key, reference, unit) in enumerate((("maxage", 30, "days"), ("maxbackup", 10, "files"),
                                                ("maxsize", 100, "MB")), 17):
        field = "audit-log-" + key
        record(f"1.2.{i}", f"{field} = {api.get(field, 'unknown')} {unit}. Guide reference {reference}. "
               "Review retention and capacity.", "FAIL" if missing else "WARN")
    record("1.2.20", "Review API timeout against observed load")
    for i in (27, 28):
        record(f"1.2.{i}", "Review provider configuration and rewrite coverage",
               "FAIL" if d["encryption"] == "disabled" else "WARN")
    record("1.2.29", "Review configured API cipher list in startup and negotiated TLS separately")
    record("1.3.1", "Review terminated Pod GC threshold under pressure")
    for prefix, component, start in [("1.3", "controller-manager", 2), ("1.4", "scheduler", 1)]:
        f = flags.get(component, {})
        record(prefix + "." + str(start), component + " profiling disabled",
               f["profiling"] == "false" if "profiling" in f else "WARN")
        record(prefix + (".7" if start == 2 else ".2"), component + " loopback only",
               f["bind-address"] == "127.0.0.1" if "bind-address" in f else "WARN")
    cm = flags.get("controller-manager", {})
    for i, field in enumerate(("use-service-account-credentials", "service-account-private-key-file", "root-ca-file"), 3):
        record(f"1.3.{i}", field, cm[field] == "true" if i == 3 and field in cm else bool(cm.get(field)) if cm else "WARN")
    record("1.3.6", "Verify server certificate rotation over time")
    for i, field in [(1, "anonymousDisabled"), (2, "webhook"), (3, "clientCA"), (4, "noReadOnlyPort"),
                     (5, "idleBounded"), (6, "iptablesChains"), (9, "servingPair"),
                     (13, "pidsBounded"), (14, "seccompDefault")]:
        values = [n["kubelet"].get(field) for n in nodes]
        record(f"4.2.{i}", f"{field} across nodes {values}",
               False if False in values else True if all(values) else "WARN")
    for i, review in [(7, "Hostname override"), (8, "Event rate versus loss"),
                      (10, "K3s client renewal"), (11, "Serving certificate rotation"),
                      (12, "Negotiated kubelet cipher suites")]:
        record(f"4.2.{i}", review)
    listeners = [n["proxyMetrics"] for n in nodes]
    record("4.3.1", "Proxy metrics on loopback", "FAIL" if "external" in listeners else
           "PASS" if all(x == "loopback" for x in listeners) else "WARN")

    for i, category in enumerate(("admin", "secrets", "wildcard", "pods", "defaultAccounts",
                                  "tokenMounts", "masters", "delegation", "volumes", "nodeProxy",
                                  "csr", "webhooks", "tokens"), 1):
        record(f"5.1.{i}", "Review scope and necessity in RBAC and workload inventory: " + category)
    record("5.2.1", "PodSecurity loaded with enforced namespaces",
           "PodSecurity" in plugins and any(d["psa"].values()) if flags.get("complete") else "WARN")
    for i, field in enumerate(("privileged", "hostPID", "hostIPC", "hostNetwork", "escalation", "root",
                               "netRaw", "added", "windows", "hostPaths", "hostPorts"), 2):
        if field == "windows":
            record("5.2.10", "Linux nodes only", "NA")
            continue
        count = sum(bool(c[field]) for c in d["containers"])
        record(f"5.2.{i}", f"{field} observed on {count} containers. Review admission and exceptions.")
    record("5.3.1", "K3s filter chains on every node and tested isolation path",
           True if all(n["policyChains"] for n in nodes) and d["network"]["test"] == "isolated" else "WARN")
    missing = sorted(set(d["psa"]) - {p.split("/")[0] for p in d["network"]["policies"]})
    record("5.3.2", "Namespaces without policies " + ", ".join(missing), not missing)
    record("5.4.1", "Review Secret environment consumers in containers")
    record("5.4.2", "Review external custody and signing key boundaries")
    record("5.5.1", f"ImagePolicyWebhook observed = {'ImagePolicyWebhook' in plugins}. Review alternative provenance controls.",
           "ImagePolicyWebhook" in plugins if flags.get("complete") else "WARN")
    record("5.6.1", "Compare namespace owners and effective grants")
    record("5.6.2", "Explicit RuntimeDefault across observed containers",
           all(c["seccomp"] == "RuntimeDefault" for c in d["containers"]))
    record("5.6.3", "Review pod and container security settings, including system add-ons")
    record("5.6.4", "No active default namespace Pods",
           not any(c["pod"].startswith("default/") for c in d["containers"]))
    ids = [f"{prefix}.{n}" for prefix, count in GROUPS.items() for n in range(1, count + 1)]
    if set(ids) != set(results):
        raise ValueError("incomplete guide crosswalk")
    return dict(guide=GUIDE, counts=Counter(x["status"] for x in results.values()),
                controls={k: results[k] for k in ids})
