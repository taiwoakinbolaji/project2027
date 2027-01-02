"""Run over Colima SSH only. Send complete SQLite snapshots to the host in memory."""
import io
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import tarfile
import tempfile
import time


def consistent_copy(source, directory):
    # Never open the live database writable or bypass the SQLite WAL/locking protocol.
    target = directory / source.name
    deadline = time.monotonic() + 90

    def progress(*_):
        if time.monotonic() > deadline:
            raise TimeoutError("SQLite snapshot deadline")

    db = sqlite3.connect(source.as_uri() + "?mode=ro", uri=True, timeout=5)
    try:
        copy = sqlite3.connect(target)
        try:
            db.backup(copy, pages=256, progress=progress, sleep=0.1)
            if copy.execute("PRAGMA journal_mode=DELETE").fetchone() != ("delete",):
                raise ValueError("standalone copy required")
            if copy.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
                raise ValueError("integrity check failed")
        finally:
            copy.close()
    finally:
        db.close()
    return target.read_bytes()


def capture(server, grafana):
    if not re.fullmatch(r"/var/lib/docker/volumes/[a-f0-9]{64}/_data", server):
        raise ValueError("unexpected server volume")
    if not re.fullmatch(r"/var/lib/docker/volumes/[a-f0-9]{64}/_data/storage/pvc-[0-9a-f-]{36}_monitoring_grafana-data", grafana):
        raise ValueError("unexpected Grafana volume")
    base = Path(server) / "server"
    token = base / "token"
    if (base / "cred/encryption-config.json").exists() or (base / "db/etcd").exists():
        raise ValueError("review datastore or encryption change")
    files = [token, base / "db/state.db", Path(grafana) / "grafana.db"]
    if any(not f.is_file() or f.resolve() != f for f in files):
        raise ValueError("missing file or unsafe source")
    if not any(line.split()[1:3] == ["/dev/shm", "tmpfs"] for line in Path("/proc/mounts").read_text().splitlines()):
        raise ValueError("require tmpfs")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as tmp:
        with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as archive:
            for f in files:
                st = f.stat()
                data = f.read_bytes() if f == token else consistent_copy(f, Path(tmp))
                if not data or st.st_ino != f.stat().st_ino:
                    raise ValueError("source changed")
                if f == token:
                    original = data
                item = tarfile.TarInfo(f.name)
                item.uid, item.gid, item.mode = st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode)
                item.mtime, item.size = int(st.st_mtime), len(data)
                archive.addfile(item, io.BytesIO(data))
            if token.read_bytes() != original:
                raise ValueError("token changed")


if __name__ == "__main__":
    if sys.stdout.isatty() or sys.argv[0] != "-":
        sys.exit("Only run through make backup")
    capture(*sys.argv[1:])
