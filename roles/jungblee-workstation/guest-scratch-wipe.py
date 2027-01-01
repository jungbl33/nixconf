"""Remove guest scratch data without probing other users' mounts."""

import errno
import os
import re
import stat
import subprocess
import sys
from contextlib import contextmanager


def mounts(root, uid):
    # mountinfo escapes whitespace and backslashes. Decode once, so a literal
    # backslash followed by octal digits stays literal.
    with open(
        os.environ.get("MOUNTINFO_PATH", "/proc/self/mountinfo"),
        encoding=sys.getfilesystemencoding(),
        errors="surrogateescape",
    ) as info:
        for line in info:
            fields, fs = line.rstrip("\n").split(" - ", 1)
            target = re.sub(
                r"\\([0-7]{3})", lambda m: chr(int(m[1], 8)), fields.split(" ")[4]
            )
            if target.startswith(root + "/"):
                options = fs.split(" ", 2)[2].split(",")
                yield target, f"user_id={uid}" in options


@contextmanager
def directory(name, parent_fd=None):
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
    try:
        yield fd
    finally:
        os.close(fd)


def wipe(root, root_fd, uid, gid):
    root_dev = os.fstat(root_fd).st_dev
    failed = False
    foreign_mounts = set()
    guest_mounts = []
    for target, guest in mounts(root, uid):
        if guest:
            guest_mounts.append(target)
        else:
            foreign_mounts.add(target)

    for target in sorted(guest_mounts, key=lambda path: path.count("/"), reverse=True):
        if target in foreign_mounts:
            # Stacked mounts cannot be safely addressed by name.
            print(f"guest-scratch-wipe: ambiguous mount at {target!r}", file=sys.stderr)
            failed = True
            continue
        result = subprocess.run(
            ["umount", "--", target], stderr=subprocess.DEVNULL, check=False
        )
        if (
            result.returncode
            and subprocess.run(["umount", "-l", "--", target], check=False).returncode
        ):
            failed = True
            foreign_mounts.add(target)

    def clean_entry(fd, entry, child, remove_tree):
        st = entry.stat(follow_symlinks=False)
        remove = remove_tree or st.st_uid == uid
        if not stat.S_ISDIR(st.st_mode):
            if remove:
                os.unlink(entry.name, dir_fd=fd)
            return remove

        shared = st.st_mode & 0o002 or st.st_gid == gid
        if st.st_dev != root_dev or not (remove or shared):
            return False

        # Pin each directory, refusing symlinks and replacements between
        # the ownership check and opening it as root.
        with directory(entry.name, fd) as sub_fd:
            if not os.path.samestat(st, os.fstat(sub_fd)):
                raise OSError(errno.ESTALE, "directory changed")
            empty = walk(sub_fd, child, remove)
        if remove and empty:
            os.rmdir(entry.name, dir_fd=fd)
            return True
        return False

    def walk(fd, path, remove_tree=False):
        """Keep ancestors of skipped mounts, even in a guest-owned tree."""
        nonlocal failed
        empty = True
        with os.scandir(fd) as entries:
            for entry in entries:
                child = os.path.join(path, entry.name)
                # Even lstat can fail on someone else's FUSE mount.
                if child in foreign_mounts:
                    empty = False
                    continue
                try:
                    if not clean_entry(fd, entry, child, remove_tree):
                        empty = False
                except FileNotFoundError:
                    continue
                except OSError as exc:
                    empty = False
                    if isinstance(exc, PermissionError) or exc.errno == errno.ENOTCONN:
                        # A FUSE mount may have appeared since the first snapshot.
                        foreign_mounts.update(
                            p for p, guest in mounts(root, uid) if not guest
                        )
                        if child in foreign_mounts:
                            continue
                    print(f"guest-scratch-wipe: {child!r}: {exc}", file=sys.stderr)
                    failed = True
        return empty

    walk(root_fd, root)
    return failed


def main():
    uid = int(os.environ["GUEST_UID"])
    gid = int(os.environ["GUEST_GID"])
    failed = False
    for root in os.environ["SCRATCH_DIRS"].split():
        root = os.path.normpath(root)
        try:
            with directory(root) as fd:
                failed |= wipe(root, fd, uid, gid)
        except (FileNotFoundError, NotADirectoryError) as exc:
            # Missing roots and symlinks are optional. Missing mountinfo or
            # umount, on the other hand, must fail the reset.
            if exc.filename != root:
                raise
        except OSError as exc:
            print(f"guest-scratch-wipe: {root!r}: {exc}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
