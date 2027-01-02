"""Offline tests. Never contact the lab, Keychain or a real repository."""
import importlib.util
import io
import os
from pathlib import Path
import plistlib
import sqlite3
import tarfile
import tempfile
import unittest
from unittest.mock import patch


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).resolve().parents[1] / "scripts" / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


host, vm = load("backup"), load("backup_sqlite")


class Recovery(unittest.TestCase):
    def test_online_copy_sees_committed_wal_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            source = base / "live.db"
            work = base / "copy"
            work.mkdir()
            writer = sqlite3.connect(source)
            try:
                writer.execute("PRAGMA journal_mode=WAL")
                writer.execute("CREATE TABLE sample(value)")
                writer.execute("INSERT INTO sample VALUES(1)")
                writer.commit()
                writer.execute("INSERT INTO sample VALUES(2)")
                data = vm.consistent_copy(source, work)
                self.assertEqual(data, (work / source.name).read_bytes())
                copy = sqlite3.connect(work / source.name)
                try:
                    self.assertEqual(copy.execute("SELECT * FROM sample").fetchall(), [(1,)])
                finally:
                    copy.close()
            finally:
                writer.close()

    def test_refuse_unknown_sources_and_symlinks(self):
        with self.assertRaises(ValueError):
            vm.capture("/etc", "/etc")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp).resolve() / "link"
            path.symlink_to(path.parent)
            with self.assertRaises(host.Failure):
                host.private(path, True)

    def test_exclusive_and_released_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            with patch.multiple(host, BASE=base, VAULT=base):
                with host.lock(), self.assertRaises(host.Busy):
                    host.lock()
                with host.lock():
                    pass

    def test_reject_extra_paths_and_links(self):
        for kind in (tarfile.REGTYPE, tarfile.SYMTYPE):
            data = io.BytesIO()
            with tarfile.open(fileobj=data, mode="w") as out:
                host.add(out, "manifest.json", b'{"version":2}')
                member = tarfile.TarInfo("../not-allowed")
                member.type = kind
                out.addfile(member)
            with self.assertRaises(host.Failure):
                host.verify_bundle(data.getvalue(), None)

    def test_retention_is_preview_only(self):
        with patch.object(host, "private"), patch.object(host, "credential", return_value=b"dummy"), \
                patch.object(host, "restic", return_value=b"[]") as restic, \
                patch.object(Path, "is_file", return_value=True), patch.object(Path, "is_symlink", return_value=False), \
                patch.object(Path, "read_bytes", return_value=b"client"), patch.object(host, "BINARY", host.digest(b"client")):
            host.repository("backup-retention", {})
            args = restic.call_args.args
            self.assertIn("--dry-run", args)
            self.assertEqual(args[-6:], ("--keep-daily", "7", "--keep-weekly", "4", "--keep-monthly", "3"))

    def test_schedule_never_loads_itself(self):
        with patch.dict(os.environ, BACKUP_HOUR="5"), patch.object(host.sys, "stdout") as stdout:
            host.schedule()
            job = plistlib.loads(stdout.buffer.write.call_args.args[0])
            self.assertEqual(job["StartCalendarInterval"], {"Hour": 5, "Minute": 0})
            self.assertEqual(job["ProgramArguments"], ["/usr/bin/make", "-s", "backup"])
            self.assertNotIn("RunAtLoad", job)

    def test_no_failure_payload_in_diagnostics(self):
        with self.assertRaises(host.Failure) as result:
            host.run([host.sys.executable, "-c", "import sys;sys.exit('never log the payload')"])
        self.assertNotIn("payload", str(result.exception))


if __name__ == "__main__":
    unittest.main()
