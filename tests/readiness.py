"""Run against synthetic data only. No cluster, Docker or Mac permissions required."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import readiness as audit


def pod():
    return {"metadata": {"namespace": "demo", "name": "app"}, "spec": {
        "securityContext": {"runAsNonRoot": True, "seccompProfile": {"type": "RuntimeDefault"}},
        "containers": [{"image": "app:1", "name": "web", "securityContext": {"runAsNonRoot": False},
                        "env": [{"name": "test", "value": "excluded-value"}]}]}}


class Assessment(unittest.TestCase):
    def test_keep_every_guide_id_and_unknown_inputs(self):
        d = dict(nodes={"server": dict(role="server", files={}, kubelet={}, proxyMetrics="unknown", policyChains=0)},
                 startup={}, encryption="unknown", containers=list(audit.containers(pod())), psa={},
                 network={"test": "inconclusive", "policies": {}})
        result = audit.cis.assess(d)["controls"]
        self.assertEqual(126, len(result))
        for key in ("1.1.9", "1.2.1", "1.2.2", "1.2.10", "1.2.27", "4.2.1", "4.3.1", "5.3.1"):
            self.assertEqual(result[key]["status"], "WARN")
        self.assertEqual(result["2.3"]["status"], "NA")
        d["nodes"]["server"]["files"]["cni"] = [["644", "0", "0"]]
        d.update(startup={"apiserver": {"anonymous-auth": "true"}}, encryption="disabled")
        result = audit.cis.assess(d)["controls"]
        for key in ("1.1.9", "1.2.1", "1.2.16", "1.2.27"):
            self.assertEqual(result[key]["status"], "FAIL")
        self.assertEqual(result["1.1.10"]["status"], "PASS")

    def test_launch_history_and_redaction(self):
        f = audit.startup("Running kube-apiserver --anonymous-auth=true\n"
                          "Loaded 1 validating admission controller(s) successfully in the following order: PodSecurity\n"
                          "Running kube-apiserver --anonymous-auth=false --token=excluded-value --client-ca-file=/excluded\n"
                          "Loaded 2 mutating admission controller(s) successfully in the following order: ServiceAccount")
        self.assertEqual(f["apiserver"], {"anonymous-auth": "false", "client-ca-file": True})
        self.assertFalse(f["complete"])
        self.assertNotIn("PodSecurity", f["admission"])

    def test_audit_files_and_launch_limits_are_separate_evidence(self):
        flags = audit.startup("Running kube-apiserver --audit-log-path=/private/log --audit-policy-file=/private/policy "
                              "--audit-log-maxage=3 --audit-log-maxbackup=3 --audit-log-maxsize=20")
        self.assertNotIn("/private", json.dumps(flags))
        checks = {"audit-status": True}
        d = dict(nodes={"server": dict(role="server", files={}, kubelet={}, proxyMetrics="unknown", policyChains=0)},
                 startup=flags, encryption="unknown", containers=list(audit.containers(pod())), psa={},
                 monitoring={"checks": checks}, network={"test": "inconclusive", "policies": {}})
        result = audit.cis.assess(d)["controls"]
        self.assertEqual(result["1.2.16"]["status"], "PASS")
        for i, value in enumerate(("3 days", "3 files", "20 MB"), 17):
            row = result[f"1.2.{i}"]
            self.assertIn(value, row["evidence"])
            self.assertEqual(row["status"], "WARN")
        checks["audit-status"] = False
        self.assertEqual(audit.cis.assess(d)["controls"]["1.2.16"]["status"], "FAIL")

    def test_kernel_activity_and_notices_are_distinct(self):
        def sample(value):
            return {"status": "success", "data": {"result": [{"value": [0, value]}]}}
        with patch.object(audit, "endpoint", side_effect=[sample("22"), sample("0"), sample("0")]):
            self.assertEqual(audit.security_signals(), {"kernelEvents5m": 22, "kernelDrops5m": 0, "nginxNotices1h": 0})
        with patch.object(audit, "endpoint", side_effect=[sample("NaN"), {"status": "error"}, RuntimeError()]):
            self.assertEqual(list(audit.security_signals().values()), [None, None, None])

    def test_pod_override_and_no_raw_environment(self):
        p = pod()
        p["status"] = {"containerStatuses": [{"name": "web", "user": {"linux": {"uid": 0}}}]}
        c, = audit.containers(p)
        self.assertFalse(c["nonRootRequired"])
        self.assertTrue(c["root"] and c["escalation"])
        self.assertEqual(c["seccomp"], "RuntimeDefault")
        self.assertFalse(c["pinned"])
        self.assertNotIn("excluded-value", json.dumps(c))

    def test_wildcards_and_privileged_subresources(self):
        categories = audit.risks({"verbs": ["*"], "resources": ["*"]})
        self.assertTrue({"wildcard", "secrets", "rbac", "pods", "delegation", "tokens"} <= set(categories))
        self.assertEqual(["secrets"], audit.risks({"verbs": ["watch"], "resources": ["secrets"]}))
        self.assertEqual([], audit.risks({"verbs": ["get"], "resources": ["pods"]}))
        self.assertIn("nodeProxy", audit.risks({"verbs": ["get"], "resources": ["nodes/*"]}))

    def test_policy_selector_intersection(self):
        selector = {"matchLabels": {"team": "ops"}, "matchExpressions": [
            {"key": "app", "operator": "In", "values": ["a", "b"]}]}
        self.assertTrue(audit.matches(selector, {"team": "ops", "app": "a"}))
        self.assertFalse(audit.matches(selector, {"app": "a"}))
        self.assertFalse(audit.matches(selector, {"team": "ops"}))
        self.assertTrue(audit.matches({}, {}))

    def test_dns_failure_and_http_denial_do_not_prove_isolation(self):
        for code, output, expected in [(6, "000", "inconclusive"), (1, "", "inconclusive"), (0, "403", "reachable")]:
            with patch.object(audit, "get", return_value=[]), patch.object(
                    audit, "run", side_effect=[(0, "200"), (code, output), (1, "")]):
                self.assertEqual(audit.network([])["test"], expected)

    def test_critical_blocks_even_when_ci_gate_passed(self):
        data = dict(trivy=dict(available=True, database="2026-01-01T00:00:00Z", critical={"proxy": 1}, blocked=0),
                    recovery=dict(snapshots=0, loaded=False), monitoring=dict(integrations=0, heartbeat=False, checks={}),
                    encryption="disabled", rbac=dict(expectedAccess=True, decisions=[]), startup={}, containers=[],
                    vm=dict(falcoProcesses=0), network=dict(test="isolated", selected={}, tlsIngress={}))
        self.assertTrue(any(v["severity"] == "Critical" and v["priority"] == 0 for v in audit.findings(data)))

    def test_process_alone_cannot_clear_security_gaps(self):
        m = dict(integrations=0, heartbeat=False, checks={"audit-status": True, "security-status": False},
                 security={"kernelEvents5m": 10, "kernelDrops5m": None})
        data = dict(trivy=dict(available=False), recovery=dict(snapshots=0, loaded=False), monitoring=m,
                    encryption="disabled", rbac=dict(expectedAccess=True, decisions=[]), startup={}, containers=[],
                    vm=dict(falcoProcesses=1), network=dict(test="isolated", selected={}, tlsIngress={}))

        def areas():
            return {item["area"] for item in audit.findings(data)}

        self.assertTrue({"Security pipeline", "API audit", "Runtime detection"} <= areas())
        m["checks"]["security-status"] = True
        m["security"]["kernelDrops5m"] = 0
        self.assertFalse({"Security pipeline", "Runtime detection"} & areas())
        m["security"]["kernelDrops5m"] = 1
        self.assertIn("Runtime detection", areas())
        m["security"]["kernelDrops5m"] = 0
        data["vm"]["falcoProcesses"] = 2
        self.assertIn("Runtime detection", areas())
        digest = "sha256:" + "a" * 64
        data["trivy"] = dict(available=True, database="2026-01-01T00:00:00Z", critical={}, blocked=0, digests=[digest])
        container, = audit.containers(pod())
        data["containers"] = [dict(container, account=a, pod=f"logging/{a}-abc", pinned=True,
                                   image="example@" + digest, readOnly=True, escalation=False)
                              for a in ("audit-reader", "falco-pilot")]
        self.assertTrue("Sensor access" in areas())
        self.assertFalse({"Sensor drift", "Sensor scan gap"} & areas())
        data["containers"][0]["tokenMounts"] = True
        data["trivy"]["digests"] = []
        self.assertTrue({"Sensor drift", "Sensor scan gap"} <= areas())

    def test_private_storage_no_replacement_or_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(audit, "report", return_value="sample"):
            root = Path(tmp).resolve()
            base = root / "operator"
            base.mkdir(mode=0o700)
            first = audit.publish({}, base)
            self.assertNotEqual(first, audit.publish({}, base))
            for path in (base / "assessments" / first).iterdir():
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            os.chmod(base, 0o755)
            with self.assertRaises(PermissionError):
                audit.publish({}, base)
            link = root / "alias"
            link.symlink_to(base)
            with self.assertRaises(PermissionError):
                audit.publish({}, link)


if __name__ == "__main__":
    unittest.main()
