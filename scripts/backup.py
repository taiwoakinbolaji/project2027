"""Single-Mac project2027 recovery sets. Never print raw subprocess output."""
import base64
import bz2
import ctypes
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import sqlite3
import stat
import subprocess
import sys
import tarfile
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
BASE = HOME / ".config/project2027"
VAULT = BASE / "backups"
REPO = VAULT / "restic-v1"
STATE = VAULT / "status.json"
RESTIC = ROOT / ".local/restic"
VERSION = "0.20.0"
BINARY = "9263cc41641f056b32a09ac133974bed8359d3310d2f42f9e9e46b19760d80bf"
PACKED = "0962c515acd9fb6937a658e9d8505200f72a6a0c6a2d334c0290b8002377dfb7"
SERVER = "k3d-project2027-server-0"
NODES = (SERVER, "k3d-project2027-agent-0", "k3d-project2027-agent-1")
DOCKER = ["docker", "--context", "colima-project2027"]
KUBE = ["kubectl", "--kubeconfig", str(HOME / ".kube/project2027.yaml"),
        "--context", "k3d-project2027", "--request-timeout=15s"]
TAG = "project2027-v1"
ARCHIVE = "project2027.tar"
DATABASES = ("state.db", "grafana.db")
INPUTS = ["backups/project2027-ca-v1.sealed-backup", "argocd/argocd.localhost.crt",
          "argocd/argocd.localhost.key"] + ["monitoring/" + name for name in
          ("monitoring.crt", "monitoring.key", "node.crt", "node.key", "grafana", "secret-key",
           "users", "metrics", "netrc")]
METRICS = ("last_success_timestamp_seconds", "duration_seconds", "size_bytes",
           "failures_total", "last_failure_timestamp_seconds", "repository_available",
           "last_verify_failure_timestamp_seconds", "last_verify_timestamp_seconds", "last_restore_test_timestamp_seconds",
           "last_restore_failure_timestamp_seconds", "last_probe_timestamp_seconds")


class Failure(Exception):
    """Only constant diagnostic strings may reach logs."""


class Busy(Failure):
    """Host lock is already held."""


def require(ok, message):
    if not ok:
        raise Failure(message)


def log(event, **fields):
    print(json.dumps(dict(timestamp=int(time.time()), event=event, **fields), sort_keys=True), flush=True)


def run(args, data=b"", timeout=60, fds=()):
    try:
        result = subprocess.run(args, input=data, capture_output=True, cwd=ROOT,
                                timeout=timeout, pass_fds=fds, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise Failure(f"Unable to run {Path(args[0]).name} or timeout") from None
    require(result.returncode == 0, f"{Path(args[0]).name} failed ({result.returncode})")
    return result.stdout


def digest(data):
    return hashlib.sha256(data).hexdigest()


def private(path, directory=False):
    info = path.lstat()
    kind = stat.S_ISDIR if directory else stat.S_ISREG
    require(kind(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077
            and path.resolve() == path, "Require owner-only real directories and files")


def install():
    require(sys.platform == "darwin" and os.uname().machine == "arm64", "Requires macOS ARM64")
    if RESTIC.exists() and digest(RESTIC.read_bytes()) == BINARY:
        return
    url = f"https://github.com/restic/restic/releases/download/v{VERSION}/restic_{VERSION}_darwin_arm64.bz2"
    raw = run(["curl", "-fsSL", "--retry", "3", url], timeout=180)
    require(digest(raw) == PACKED, "Restic archive checksum mismatch")
    binary = bz2.decompress(raw)
    require(digest(binary) == BINARY, "Restic binary checksum mismatch")
    RESTIC.parent.mkdir(exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=RESTIC.parent, delete=False) as f:
        f.write(binary)
        os.fchmod(f.fileno(), 0o700)
    os.replace(f.name, RESTIC)


def credential(create=False):
    # Native login Keychain, not argv, environment variables or command substitution.
    api = ctypes.CDLL("/System/Library/Frameworks/Security.framework/Security")
    service, account = b"project2027-restic-v1", b"project2027"
    args = (None, len(service), service, len(account), account)
    if create:
        value = secrets.token_urlsafe(32).encode()
        rc = api.SecKeychainAddGenericPassword(*args, len(value), value, None)
        require(rc == 0, "Cannot create unique Keychain item. Preserve existing credentials")
    length, ptr = ctypes.c_uint32(), ctypes.c_void_p()
    rc = api.SecKeychainFindGenericPassword(*args, ctypes.byref(length), ctypes.byref(ptr), None)
    require(rc == 0, "Unlock login Keychain or recover project2027-restic-v1")
    try:
        password = ctypes.string_at(ptr, length.value)
        require(len(password) >= 32, "Invalid repository credential")
        return password
    finally:
        api.SecKeychainItemFreeContent(None, ptr)


def restic(password, *args, data=b""):
    rd, wr = os.pipe()
    try:
        with os.fdopen(wr, "wb") as stream:
            stream.write(password + b"\n")
        return run([str(RESTIC), "--no-cache", "--repo", str(REPO),
                    "--password-file", f"/dev/fd/{rd}", *args], data, timeout=1800, fds=(rd,))
    finally:
        os.close(rd)


def inventory():
    run(["make", "-s", "status"], timeout=120)
    require(run(KUBE + ["config", "current-context"]).strip() == b"k3d-project2027", "Check kubeconfig")
    nodes = json.loads(run(KUBE + ["get", "nodes", "-o", "json"]))["items"]
    mounts = {}
    for node in nodes:
        name = node["metadata"]["name"]
        require(name in NODES, "Unknown node")
        meta = json.loads(run(DOCKER + ["inspect", name]))[0]
        require(meta["Config"]["Labels"]["k3d.cluster"] == "project2027", "Wrong Docker cluster")
        mount, = [m for m in meta["Mounts"] if m["Destination"] == "/var/lib/rancher/k3s"]
        require(mount["Type"] == "volume" and re.fullmatch(r"/var/lib/docker/volumes/[0-9a-f]{64}/_data",
                                                           mount["Source"]), "Review Docker mount")
        mounts[name] = mount["Source"]
    require(set(mounts) == set(NODES), "Require all three project nodes")
    status = run(DOCKER + ["exec", SERVER, "k3s", "secrets-encrypt", "status"])
    require(b"Encryption Status: Disabled" in status, "Review encryption material before backup")
    run(DOCKER + ["exec", SERVER, "sh", "-ec",
                  "cd /var/lib/rancher/k3s/server; test -s db/state.db && test -s token && test ! -e db/etcd"])
    volumes = {}
    for pv in json.loads(run(KUBE + ["get", "pv", "-o", "json"]))["items"]:
        spec = pv["spec"]
        ref = spec["claimRef"]
        claim = ref["namespace"] + "/" + ref["name"]
        term, = spec["nodeAffinity"]["required"]["nodeSelectorTerms"]
        expr, = term["matchExpressions"]
        node, = expr["values"]
        path = spec["local"]["path"]
        require(node in mounts and expr["key"] == "kubernetes.io/hostname" and expr["operator"] == "In"
                and spec["storageClassName"] == "local-path" and pv["status"]["phase"] == "Bound"
                and path == f"/var/lib/rancher/k3s/storage/pvc-{ref['uid']}_{claim.replace('/', '_')}",
                "Unknown PV type, binding or path")
        volumes[claim] = dict(node=node, path=path, pv=pv["metadata"]["name"],
                              reclaim=spec["persistentVolumeReclaimPolicy"], capacity=spec["capacity"]["storage"])
    require(set(volumes) == {"monitoring/grafana-data", "monitoring/storage-tempo-0", "logging/storage-loki-0",
                            "monitoring/prometheus-lab-prometheus-db-prometheus-lab-prometheus-0"},
            "Reclassify changed PVC inventory before backing up")
    sealers = run(KUBE + ["-n", "sealed-secrets", "get", "secret", "-l",
                          "sealedsecrets.bitnami.com/sealed-secrets-key", "-o", "name"]).decode().splitlines()
    require(sealers, "No sealing keys found")
    run(KUBE + ["-n", "cert-manager", "get", "secret", "project2027-ca", "-o", "name"])
    return dict(datastore="SQLite", server=SERVER, path="/var/lib/rancher/k3s/server/db/state.db",
                k3s=nodes[0]["status"]["nodeInfo"]["kubeletVersion"], mounts=mounts, claims=volumes,
                sealing_keys=sealers, git=run(["git", "rev-parse", "HEAD"]).decode().strip())


def keys():
    items = json.loads(run(KUBE + ["-n", "sealed-secrets", "get", "secrets", "-l",
                                   "sealedsecrets.bitnami.com/sealed-secrets-key", "-o", "json"]))["items"]
    return json.dumps({"kind": "List", "apiVersion": "v1", "items": [
        dict(kind="Secret", apiVersion="v1", type=obj["type"], data=obj["data"],
             metadata={key: obj["metadata"][key] for key in ("name", "namespace", "labels")})
        for obj in items]}, sort_keys=True).encode()


def add(archive, name, data, source=None):
    item = source or tarfile.TarInfo(name)
    item.size = len(data)
    if source is None:
        item.mode, item.uid, item.gid = 0o600, os.getuid(), os.getgid()
    archive.addfile(item, io.BytesIO(data))
    return dict(sha256=digest(data), size=item.size, uid=item.uid, gid=item.gid, mode=item.mode)


def bundle(info):
    grafana = info["claims"]["monitoring/grafana-data"]
    path = info["mounts"][grafana["node"]] + grafana["path"].removeprefix("/var/lib/rancher/k3s")
    require(re.fullmatch(r"/[a-z0-9/_-]+", path), "Unexpected Grafana path")
    run(["make", "-s", "ca-verify"])
    anchor = (BASE / "project2027-ca.crt").read_bytes()
    public = run(KUBE + ["-n", "cert-manager", "get", "secret", "project2027-ca", "-o",
                         r"jsonpath={.data.tls\.crt}"])
    require(base64.b64decode(public, validate=True) == anchor, "CA does not match verified archive")
    live_key = run(KUBE + ["-n", "monitoring", "get", "secret", "grafana-admin", "-o",
                           "jsonpath={.data.secret-key}"])
    require(base64.b64decode(live_key, validate=True) == (BASE / "monitoring/secret-key").read_bytes(),
            "Grafana encryption key mismatch")
    sealing = keys()
    raw = run(["colima", "ssh", "--profile", "project2027", "--", "sudo", "-n", "python3", "-IB", "-",
               info["mounts"][SERVER], path], Path(__file__).with_name("backup_sqlite.py").read_bytes(), timeout=240)
    require(keys() == sealing, "Sealing key registry changed during capture")
    output = io.BytesIO()
    files = {}
    with tarfile.open(fileobj=output, mode="w") as out:
        with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as source:
            require(source.getnames() == ["token", *DATABASES], "Unexpected snapshot contents")
            for entry in source:
                require(entry.isfile(), "Unexpected archive type")
                files[entry.name] = add(out, entry.name, source.extractfile(entry).read(), entry)
        files["keys.json"] = add(out, "keys.json", sealing)
        files["project2027-ca.crt"] = add(out, "project2027-ca.crt", anchor)
        # Reuse the verified encrypted CA archive. Include the current allowlisted
        # operator inputs directly inside the encrypted snapshot for replacement hosts.
        for name in INPUTS:
            private(BASE / name)
            files[name] = add(out, name, (BASE / name).read_bytes())
        # Node passwords live in container layers, outside the K3s data volume.
        for node in NODES:
            raw_password = run(DOCKER + ["exec", node, "tar", "-C", "/etc/rancher/node", "-cf", "-", "password"])
            with tarfile.open(fileobj=io.BytesIO(raw_password), mode="r:") as password:
                entry, = password.getmembers()
                require(entry.isfile() and entry.name == "password", "Review node password path")
                name = "nodes/" + node + "/password"
                data = password.extractfile(entry).read()
                entry.name = name
                files[name] = add(out, name, data, entry)
        manifest = dict(version=2, inventory=info, files=files)
        add(out, "manifest.json", json.dumps(manifest, sort_keys=True).encode())
    return output.getvalue()


def check_database(path, sealers):
    db = sqlite3.connect(path.as_uri() + "?immutable=1&mode=ro", uri=True)
    try:
        db.execute("PRAGMA trusted_schema=OFF")
        require(db.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "SQLite integrity failure")
        if path.name == "state.db":
            # Inspect existence only. Never query the Secret payload column.
            names = ["cert-manager/project2027-ca", "monitoring/grafana-admin"] + [
                "sealed-secrets/" + name.split("/")[-1] for name in sealers]
            for name in names:
                row = db.execute("SELECT deleted FROM kine WHERE name=? ORDER BY id DESC LIMIT 1",
                                 ("/registry/secrets/" + name,)).fetchone()
                require(row == (0,), "Expected recovery record missing in Kine")
        else:
            for table in ("user", "migration_log"):
                require(db.execute(f"SELECT 1 FROM {table} LIMIT 1").fetchone(), "Incomplete Grafana database")
    finally:
        db.close()


def verify_bundle(payload, directory):
    expected = {"token", *DATABASES, "keys.json", "project2027-ca.crt", *INPUTS}
    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:") as archive:
        members = archive.getmembers()
        require(all(m.isfile() for m in members), "Unexpected archive type")
        manifest = json.load(archive.extractfile("manifest.json"))
        if manifest["version"] == 2:
            expected.update("nodes/" + name + "/password" for name in NODES)
        require(len(members) == len(expected) + 1 and set(archive.getnames()) == expected | {"manifest.json"},
                "Invalid recovery set")
        require(manifest["version"] in (1, 2) and set(manifest["files"]) == expected, "Unknown backup format")
        sealers = manifest["inventory"]["sealing_keys"]
        for name in expected:
            m = archive.getmember(name)
            data = archive.extractfile(m).read()
            require(data and manifest["files"][name] == dict(sha256=digest(data), size=len(data),
                    uid=m.uid, gid=m.gid, mode=m.mode), "Content or ownership metadata mismatch")
            if name == "keys.json":
                items = json.loads(data)["items"]
                require(items and sorted("secret/" + i["metadata"]["name"] for i in items) == sorted(sealers)
                        and all(i["metadata"]["namespace"] == "sealed-secrets" and i["type"] == "kubernetes.io/tls"
                                and set(i["data"]) == {"tls.key", "tls.crt"}
                                and all(base64.b64decode(v, validate=True) for v in i["data"].values())
                                for i in items), "Sealing key inventory mismatch")
            if name == "token" or name.startswith("nodes/"):
                require(m.uid == m.gid == 0 and m.mode == 0o600 and len(data.strip()) >= 16, "Invalid K3s token metadata")
            if name in DATABASES:
                require((m.uid, m.gid) == ((0, 0) if name == "state.db" else (472, 472)),
                        "Review Linux database ownership")
                require(m.mode in ((0o600, 0o640, 0o644) if name == "state.db" else (0o600, 0o640, 0o660)),
                        "Review Linux database permissions")
                if directory is not None:
                    # Never extract arbitrary names, ownership, links or raw credentials onto the Mac.
                    path = directory / name
                    with path.open("xb") as f:
                        f.write(data)
                    private(path)
                    require(stat.S_IMODE(path.stat().st_mode) == 0o600 and digest(path.read_bytes()) == digest(data),
                            "Isolated file verification failed")
                    check_database(path, sealers)
    return len(expected), manifest["version"]


def lock():
    for path in (BASE, VAULT):
        private(path, True)
    fd = os.open(VAULT / "operation.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        raise Busy("Another backup operation is active") from None
    return os.fdopen(fd, "r+")


def save(state):
    with tempfile.NamedTemporaryFile(dir=VAULT, mode="w", delete=False) as tmp:
        json.dump(state, tmp)
    os.replace(tmp.name, STATE)
    metrics = "".join(f"project2027_backup_{key} {state[key]}\n" for key in METRICS)
    try:
        # Only publish numeric outcomes to the existing server node's read-only host mount.
        for node in NODES:
            labels = json.loads(run(DOCKER + ["inspect", "--format", "{{json .Config.Labels}}", node], timeout=5))
            require(labels.get("k3d.cluster") == "project2027" and
                    labels.get("k3d.role") == ("server" if node == SERVER else "agent"), "Wrong target")
            # The DaemonSet opens this directory even on nodes without a metrics file.
            run(DOCKER + ["exec", node, "sh", "-ec",
                          "umask 022; mkdir -p /var/lib/project2027-backup; test ! -L /var/lib/project2027-backup"])
        run(DOCKER + ["exec", "-i", SERVER, "sh", "-ec",
                      "umask 022; cd /var/lib/project2027-backup; "
                      "tmp=$(mktemp .metrics.XXXXXX); cat > \"$tmp\"; chmod 644 \"$tmp\"; mv \"$tmp\" backup.prom"],
            metrics.encode(), timeout=10)
    except Exception:
        log("metrics_unavailable", hint="Check Colima and retry backup-status")


def schedule():
    hour = int(os.environ.get("BACKUP_HOUR", 3))
    require(0 <= hour <= 23, "BACKUP_HOUR must be 0 through 23")
    job = dict(Label="dev.project2027.backup", WorkingDirectory=str(ROOT),
               StandardOutPath=str(VAULT / "scheduled.jsonl"), Umask=0o077,
               ProgramArguments=["/usr/bin/make", "-s", "backup"],
               StartCalendarInterval=dict(Hour=hour, Minute=0),
               EnvironmentVariables=dict(PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"))
    sys.stdout.buffer.write(plistlib.dumps(job))


def repository(action, state):
    require(RESTIC.is_file() and not RESTIC.is_symlink() and digest(RESTIC.read_bytes()) == BINARY,
            "Run make install-restic")
    if action == "backup-init":
        require(os.environ.get("CONFIRM") == "project2027" and not os.path.lexists(REPO),
                "Require new approved directory and CONFIRM=project2027")
        password = credential(create=True)
        REPO.mkdir(mode=0o700)
        restic(password, "init", "--repository-version", "2")
    else:
        private(REPO, True)
        require((REPO / "config").is_file(), "Missing repository. Do not reinitialize")
        password = credential()
    filters = ["--host", "project2027", "--tag", TAG]
    snapshots = json.loads(restic(password, "snapshots", "--json", *filters))
    state["repository_available"] = 1
    snapshots.sort(key=lambda snap: snap["time"])
    if action == "backup-list":
        for snap in snapshots:
            log("snapshot", id=snap["id"], created=snap["time"], bytes=snap.get("summary", {}).get("total_bytes_processed"))
    elif action == "backup-retention":
        result = json.loads(restic(password, "forget", "--dry-run", "--json", *filters,
                                   "--keep-daily", "7", "--keep-weekly", "4", "--keep-monthly", "3"))
        for group in result:
            log("preview_only", keep=len(group.get("keep") or []),
                would_forget=[item["id"] for item in group.get("remove") or []])
    elif action == "backup":
        payload = bundle(inventory())
        verify_bundle(payload, None)
        output = restic(password, "backup", "--json", *filters, "--stdin", "--stdin-filename", ARCHIVE, data=payload)
        summary = json.loads(output.splitlines()[-1])
        require(summary["message_type"] == "summary" and summary["total_bytes_processed"] == len(payload)
                and summary.get("snapshot_id"), "Incomplete snapshot")
        state.update(last_success_timestamp_seconds=int(time.time()), size_bytes=len(payload))
        log("snapshot_created", id=summary["snapshot_id"], bytes=len(payload),
            added_bytes=summary["data_added"], added_packed_bytes=summary.get("data_added_packed"))
    elif action == "backup-verify":
        require(snapshots, "No snapshots")
        restic(password, "check", "--read-data")
        state["last_verify_timestamp_seconds"] = int(time.time())
    elif action == "restore-test":
        require(snapshots, "No snapshots")
        wanted = os.environ.get("SNAPSHOT") or snapshots[-1]["id"]
        require(wanted in {s["id"] for s in snapshots}, "Select a full project snapshot ID")
        require(b"FileVault is On" in run(["/usr/bin/fdesetup", "status"]), "Require FileVault for local scratch")
        payload = restic(password, "dump", wanted, "/" + ARCHIVE)
        with tempfile.TemporaryDirectory(prefix=".restore-test-", dir=VAULT) as directory:
            private(Path(directory), True)
            count, version = verify_bundle(payload, Path(directory))
        state["last_restore_test_timestamp_seconds"] = int(time.time())
        log("isolated_restore_verified", id=wanted, files=count, format=version, databases=2, scratch_removed=True)
    elif action == "backup-status":
        log("status", snapshots=len(snapshots), latest=snapshots[-1]["id"] if snapshots else None, **state)
        require(snapshots, "Empty repository")
    elif action != "backup-init":
        raise Failure("Unknown operation")


def main(action):
    os.umask(0o077)
    for name in list(os.environ):
        if name.startswith(("RESTIC_", "DOCKER_", "COLIMA_", "KUBECONFIG")):
            del os.environ[name]
    if action == "backup-schedule":
        return schedule()
    if action == "install-restic":
        install()
        return log("binary_verified", version=VERSION)
    if action == "backup-inventory":
        return log("inventory", **inventory())
    with lock():
        started = time.monotonic()
        state = dict.fromkeys(METRICS, 0)
        if STATE.exists():
            private(STATE)
            saved = json.loads(STATE.read_text())
            require(set(saved) <= set(METRICS) and all(type(v) in (int, float) and v >= 0 for v in saved.values()),
                    "Invalid status file")
            state.update(saved)
        state.update(repository_available=0, last_probe_timestamp_seconds=int(time.time()))
        try:
            repository(action, state)
        except Exception:
            if action == "backup":
                state["failures_total"] += 1
                state["last_failure_timestamp_seconds"] = int(time.time())
            if action == "backup-verify":
                state["last_verify_failure_timestamp_seconds"] = int(time.time())
            if action == "restore-test":
                state["last_restore_failure_timestamp_seconds"] = int(time.time())
            raise
        finally:
            elapsed = round(time.monotonic() - started, 3)
            if action == "backup":
                state["duration_seconds"] = elapsed
            if action not in ("backup-list", "backup-retention", "backup-init"):
                save(state)
        log("complete", operation=action, seconds=elapsed)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except Exception as error:
        # Exceptions from SQLite, tar and command wrappers may contain private data.
        log("failed", operation=sys.argv[1], reason=str(error) if isinstance(error, Failure) else type(error).__name__)
        sys.exit(3 if isinstance(error, Busy) else 1)
