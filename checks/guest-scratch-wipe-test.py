"""Exercise the real scratch walker without requiring mount or chown privileges."""

import errno
import os
import runpy
import socket
import sys
import tempfile
import unittest
from contextlib import contextmanager
from functools import partial
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

main = runpy.run_path(sys.argv.pop(1))["main"]
uid, gid = os.getuid(), os.getgid()


class ScratchTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "tmp"
        self.root.mkdir()
        self.info = self.root.parent / "mountinfo"
        self.info.touch()
        self.enterContext(
            patch.dict(
                os.environ,
                GUEST_UID=str(uid),
                GUEST_GID=str(gid),
                SCRATCH_DIRS=str(self.root),
                MOUNTINFO_PATH=str(self.info),
            )
        )
        self.umount = self.enterContext(
            patch("subprocess.run", return_value=Mock(returncode=0))
        )

    def mount(self, target, owner):
        with self.info.open("a") as info:
            info.write(
                f"10 1 0:10 / {target} rw shared:1 - fuse.test x rw,user_id={owner}\n"
            )

    def run_with_stat(self, stat):
        scandir = os.scandir

        @contextmanager
        def scan(fd):
            with scandir(fd) as entries:
                yield (
                    SimpleNamespace(name=entry.name, stat=partial(stat, entry))
                    for entry in entries
                )

        with patch("os.scandir", scan):
            return main()

    def test_ownership_and_mount_boundaries(self):
        outside = self.root.parent / "outside"
        outside.mkdir()
        (outside / "keep").touch()
        link = self.root.parent / "link"
        link.symlink_to(outside)
        os.environ["SCRATCH_DIRS"] += f" {link} {self.root}/missing"
        (self.root / "guest-file").touch()
        guest = self.root / "guest-dir"
        guest.mkdir()
        (guest / "escape").symlink_to(outside)
        shared = self.root / ".X11-unix"
        shared.mkdir()
        shared.chmod(0o1777)
        with socket.socket(socket.AF_UNIX) as sock:
            sock.bind(str(shared / "X0"))
        private = self.root / "private"
        private.mkdir(mode=0o700)
        (private / "keep").touch()
        group = self.root / "group"
        group.mkdir(mode=0o770)
        (group / "guest-file").touch()
        foreign = self.root / "rdp\t\n\\040"
        foreign.mkdir()
        self.mount(str(self.root) + r"/rdp\011\012\134040", uid + 1)
        self.mount(self.root, uid)
        self.mount(str(self.root) + "-other/mount", uid)

        def stat(entry, *, follow_symlinks):
            self.assertFalse(follow_symlinks)
            self.assertNotIn(entry.name, {foreign.name, "keep"})
            st = entry.stat(follow_symlinks=False)
            # The Nix sandbox has only one uid/gid. Substitute ownership alone.
            if entry.name in {shared.name, private.name, group.name}:
                fields = list(st)
                fields[4] = uid + 1
                fields[5] = gid if entry.name == group.name else gid + 1
                return os.stat_result(fields)
            return st

        self.assertEqual(self.run_with_stat(stat), 0)
        self.umount.assert_not_called()
        self.assertEqual(set(self.root.iterdir()), {shared, private, group, foreign})
        self.assertEqual(list(shared.iterdir()), [])
        self.assertEqual(list(group.iterdir()), [])
        self.assertTrue((private / "keep").exists())
        self.assertTrue((outside / "keep").exists())

    def test_stat_races(self):
        for name in ("gone", "denied", "disconnected"):
            (self.root / name).touch()

        def stat(entry, **kw):
            target = self.root / entry.name
            if entry.name == "gone":
                target.unlink()
            else:
                self.mount(target, uid + 1)
                if entry.name == "denied":
                    raise PermissionError()
                raise OSError(errno.ENOTCONN, "disconnected")
            return entry.stat(**kw)

        self.assertEqual(self.run_with_stat(stat), 0)
        self.assertEqual(
            {p.name for p in self.root.iterdir()}, {"denied", "disconnected"}
        )

    def test_nested_foreign_mount(self):
        parent = self.root / "guest"
        target = parent / "foreign"
        target.mkdir(parents=True)
        (target / "keep").touch()
        (parent / "remove").touch()
        self.mount(target, uid + 1)
        self.assertEqual(main(), 0)
        self.assertEqual(list(parent.iterdir()), [target])
        self.assertTrue((target / "keep").exists())

    def test_directory_disappears_before_open(self):
        target = self.root / "gone"
        target.mkdir()

        def stat(entry, **kw):
            st = entry.stat(**kw)
            target.rmdir()
            return st

        self.assertEqual(self.run_with_stat(stat), 0)

    def test_removal_failure(self):
        (self.root / "blocked").touch()
        with patch("os.unlink", side_effect=OSError(errno.EIO, "I/O error")):
            self.assertEqual(main(), 1)

    def test_unexplained_permission_error(self):
        (self.root / "blocked").touch()
        self.assertEqual(self.run_with_stat(Mock(side_effect=PermissionError())), 1)

    def test_lazy_unmount(self):
        target = self.root / "busy"
        target.mkdir()
        self.mount(target, uid)
        self.umount.side_effect = [Mock(returncode=1), Mock(returncode=0)]
        self.assertEqual(main(), 0)
        self.assertFalse(target.exists())
        self.assertEqual(
            self.umount.call_args.args[0], ["umount", "-l", "--", str(target)]
        )

    def test_failed_unmount_protects_contents(self):
        target = self.root / "busy"
        target.mkdir()
        (target / "keep").touch()
        self.mount(target, uid)
        self.umount.return_value.returncode = 1
        self.assertEqual(main(), 1)
        self.assertTrue((target / "keep").exists())
        self.assertEqual(
            [c.args[0] for c in self.umount.call_args_list],
            [["umount", "--", str(target)], ["umount", "-l", "--", str(target)]],
        )


if __name__ == "__main__":
    unittest.main()
