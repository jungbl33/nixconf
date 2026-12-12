#!/usr/bin/env python3
"""Private filesystem, locking, and atomic JSON helpers for Orion activity capture."""

from __future__ import annotations

import contextlib
import errno
import fcntl
import json
import os
import stat
import tempfile
from collections.abc import Iterator
from pathlib import Path

MAX_INBOX_EVENTS = 512
# Leave room for temporary siblings left behind by interrupted page installs.
MAX_INBOX_ENTRIES = 2 * MAX_INBOX_EVENTS
MAX_RECORD_BYTES = 64 * 1024
MAX_STATE_BYTES = 16 * 1024 * 1024


class PrivateIoError(RuntimeError):
    """A private transport directory, file, or lock violated ownership/mode rules."""


def serialize_json(value: object) -> str:
    """Serialize one canonical compact JSON line."""
    return (
        json.dumps(
            value,
            ensure_ascii=False,
            allow_nan=False,
            sort_keys=True,
            separators=(",", ":"),
        )
        + "\n"
    )


def require_private_directory(
    path: Path,
    label: str,
    *,
    create: bool = False,
) -> None:
    """Verify (and optionally create) a caller-owned 0700 non-symlink directory."""
    if create:
        try:
            path.mkdir(mode=0o700)
        except FileExistsError:
            pass
    try:
        details = path.lstat()
    except FileNotFoundError as error:
        raise PrivateIoError(f"{label} does not exist: {path}") from error
    if (
        not stat.S_ISDIR(details.st_mode)
        or details.st_uid != os.geteuid()
        or stat.S_IMODE(details.st_mode) != 0o700
    ):
        raise PrivateIoError(
            f"{label} must be a caller-owned real directory with mode 0700"
        )


def require_private_file_details(details: os.stat_result, label: str) -> None:
    """Verify stat metadata for a caller-owned 0600 regular file."""
    if (
        not stat.S_ISREG(details.st_mode)
        or details.st_uid != os.geteuid()
        or stat.S_IMODE(details.st_mode) != 0o600
    ):
        raise PrivateIoError(
            f"{label} must be a caller-owned regular file with mode 0600"
        )


def inbox_files(inbox: Path) -> list[Path]:
    """Enumerate a whole bounded page under the transport lock or fail closed."""
    paths: list[Path] = []
    with os.scandir(inbox) as entries:
        for count, entry in enumerate(entries, start=1):
            if count > MAX_INBOX_ENTRIES:
                raise PrivateIoError("activity inbox exceeds the entry bound")
            if entry.name.endswith(".json"):
                if len(paths) >= MAX_INBOX_EVENTS:
                    raise PrivateIoError("activity inbox exceeds the JSON entry bound")
                paths.append(inbox / entry.name)
    return paths


def read_private_text(
    path: Path,
    label: str,
    *,
    unreadable_message: str,
    max_bytes: int = MAX_RECORD_BYTES,
) -> str:
    """Read a caller-owned 0600 non-symlink UTF-8 text file; propagates FileNotFoundError."""
    flags = os.O_RDONLY | os.O_CLOEXEC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    if hasattr(os, "O_NONBLOCK"):
        flags |= os.O_NONBLOCK
    try:
        descriptor = os.open(path, flags)
    except FileNotFoundError:
        raise
    except OSError as error:
        if error.errno in (errno.ELOOP, errno.EISDIR):
            raise PrivateIoError(
                f"{label} must be a caller-owned regular file with mode 0600"
            ) from error
        raise PrivateIoError(
            f"cannot open {label}: {error.strerror or error}"
        ) from error
    try:
        details = os.fstat(descriptor)
        require_private_file_details(details, label)
        if details.st_size > max_bytes:
            raise PrivateIoError(f"{label} exceeds the file size bound")
        stream = os.fdopen(descriptor, "rb")
    except BaseException:
        os.close(descriptor)
        raise
    try:
        with stream:
            data = stream.read(max_bytes + 1)
            if len(data) > max_bytes:
                raise PrivateIoError(f"{label} exceeds the file size bound")
            return data.decode("utf-8")
    except (OSError, UnicodeDecodeError) as error:
        raise PrivateIoError(unreadable_message) from error


def fsync_directory(path: Path) -> None:
    """Flush directory entry updates to durable storage."""
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


@contextlib.contextmanager
def staged_private_file(path: Path, contents: str) -> Iterator[Path]:
    """Create and fsync a 0600 temporary sibling file, removing it on exit."""
    descriptor, temporary_name = tempfile.mkstemp(
        dir=path.parent,
        prefix=f".{path.name}.",
    )
    temporary = Path(temporary_name)
    try:
        try:
            stream = os.fdopen(descriptor, "w", encoding="utf-8")
        except BaseException:
            os.close(descriptor)
            raise
        with stream as output:
            os.fchmod(output.fileno(), 0o600)
            _ = output.write(contents)
            output.flush()
            os.fsync(output.fileno())
        yield temporary
    finally:
        temporary.unlink(missing_ok=True)


def atomic_write_text(
    path: Path,
    contents: str,
    *,
    parent_label: str = "state parent",
) -> None:
    """Atomically replace a private 0600 file inside an existing 0700 parent."""
    require_private_directory(path.parent, parent_label, create=False)
    with staged_private_file(path, contents) as temporary:
        _ = temporary.replace(path)
        fsync_directory(path.parent)


@contextlib.contextmanager
def exclusive_lock(
    lock_path: Path,
    *,
    label: str,
    create_parent: bool = False,
) -> Iterator[None]:
    """Acquire an exclusive flock on a caller-owned 0600 non-symlink lock file."""
    require_private_directory(
        lock_path.parent,
        f"{label} parent",
        create=create_parent,
    )
    flags = os.O_CREAT | os.O_RDWR | os.O_CLOEXEC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        descriptor = os.open(lock_path, flags, 0o600)
    except OSError as error:
        if error.errno in (errno.ELOOP, errno.EISDIR):
            raise PrivateIoError(
                f"{label} must be a caller-owned regular file with mode 0600"
            ) from error
        raise PrivateIoError(
            f"cannot open {label}: {error.strerror or error}"
        ) from error
    try:
        require_private_file_details(os.fstat(descriptor), label)
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)
