"""Unlock Orion's existing login keyring without replacing its daemon.

The optional argument names an agenix-provisioned password file; otherwise read stdin.
This uses GNOME Keyring's internal unlock method from the host package.
It never creates a collection, changes aliases, or starts a Secret Service.
"""

from __future__ import annotations

import os
from pathlib import Path
import resource
import select
import stat
import sys
import threading
import time
from collections.abc import Callable
from typing import IO

SERVICE_PATH = "/org/freedesktop/secrets"
SERVICE_INTERFACE = "org.freedesktop.Secret.Service"
BUS_NAME = "org.freedesktop.DBus"
BUS_PATH = "/org/freedesktop/DBus"
EXIT_TRANSIENT = 1
EXIT_CONFIG = 78


class UnlockError(Exception):
    """Safe, redacted operator-facing failure from one unlock phase."""

    exit_code: int = EXIT_TRANSIENT


class TransientUnlockError(UnlockError):
    """Retryable failure while waiting for the session bus or keyring service."""

    exit_code: int = EXIT_TRANSIENT


class PermanentUnlockError(UnlockError):
    """Non-retryable credential, collection, or policy failure requiring repair."""

    exit_code: int = EXIT_CONFIG


def _run_with_timeout(gio, seconds: float, action: Callable[[object], object]):
    cancellable = gio.Cancellable()
    timeout = threading.Timer(seconds, cancellable.cancel)
    timeout.daemon = True
    timeout.start()
    try:
        return action(cancellable)
    finally:
        timeout.cancel()
        timeout.join()


def _read_credential(
    credential_path: Path | None,
    *,
    stdin: IO[bytes],
    monotonic: Callable[[], float],
    uid: int,
) -> bytearray:
    password = bytearray()
    try:
        if credential_path is not None:
            descriptor = os.open(
                credential_path,
                os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK,
            )
            try:
                metadata = os.fstat(descriptor)
                if (
                    not stat.S_ISREG(metadata.st_mode)
                    or metadata.st_uid not in (0, uid)
                    or metadata.st_mode & 0o077
                    or metadata.st_size > 4097
                ):
                    raise ValueError
                while len(password) <= 4097:
                    chunk = os.read(descriptor, 4098 - len(password))
                    if not chunk:
                        break
                    password.extend(chunk)
            finally:
                os.close(descriptor)
        else:
            input_deadline = monotonic() + 5
            while len(password) <= 4097:
                remaining = input_deadline - monotonic()
                if remaining <= 0 or not select.select([stdin], [], [], remaining)[0]:
                    raise TimeoutError
                value = os.read(stdin.fileno(), 4098 - len(password))
                if not value:
                    break
                password.extend(value)
        if password.endswith(b"\n"):
            del password[-1:]
        if not password or len(password) > 4096 or any(c in password for c in (0, 10, 13)):
            raise ValueError
        password.decode("utf-8", errors="strict")
        return password
    except Exception:
        password[:] = b"\0" * len(password)
        raise PermanentUnlockError("The keyring credential is unavailable or invalid.") from None


def unlock_keyring(
    credential_path: Path | None = None,
    *,
    gio,
    glib,
    bus_address: str,
    stdin: IO[bytes],
    monotonic: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
    stdout: IO[str] = sys.stdout,
) -> None:
    """Connect to the existing session bus, verify the login collection, and unlock it."""
    caller_uid = os.getuid()
    connection = None
    session = None
    owner = None
    password = bytearray()
    deadline = monotonic() + 120
    flags = gio.DBusCallFlags.NO_AUTO_START

    def call(destination, path, interface, method, parameters):
        remaining = int((deadline - monotonic()) * 1000)
        if remaining <= 0:
            raise TimeoutError
        result = connection.call_sync(
            destination,
            path,
            interface,
            method,
            parameters,
            None,
            flags,
            min(5000, remaining),
            None,
        )
        return result.unpack()

    def run_stage(
        failure_message: str,
        action: Callable[[], object],
        *,
        error_cls: type[UnlockError],
    ):
        try:
            return action()
        except UnlockError:
            raise
        except Exception:
            # Remote errors and credential values must never reach logs or traceback.
            raise error_cls(failure_message) from None

    try:
        connection = run_stage(
            "Could not connect to the existing user session bus.",
            lambda: _run_with_timeout(
                gio,
                5,
                lambda cancellable: gio.DBusConnection.new_for_address_sync(
                    bus_address,
                    gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                    | gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
                    None,
                    cancellable,
                ),
            ),
            error_cls=TransientUnlockError,
        )

        def wait_for_owner() -> str:
            while True:
                try:
                    (resolved_owner,) = call(
                        BUS_NAME,
                        BUS_PATH,
                        BUS_NAME,
                        "GetNameOwner",
                        glib.Variant("(s)", ("org.freedesktop.secrets",)),
                    )
                    return resolved_owner
                except glib.Error as error:
                    if (
                        gio.DBusError.get_remote_error(error)
                        != "org.freedesktop.DBus.Error.NameHasNoOwner"
                    ):
                        raise
                    remaining = deadline - monotonic()
                    if remaining <= 0:
                        raise TimeoutError from None
                    sleep(min(0.25, remaining))

        owner = run_stage(
            "The existing keyring service did not become available.",
            wait_for_owner,
            error_cls=TransientUnlockError,
        )

        def verify_collection() -> tuple[str, bool]:
            (owner_uid,) = call(
                BUS_NAME,
                BUS_PATH,
                BUS_NAME,
                "GetConnectionUnixUser",
                glib.Variant("(s)", (owner,)),
            )
            if owner_uid != caller_uid:
                raise ValueError
            (login_path,) = call(
                owner,
                SERVICE_PATH,
                SERVICE_INTERFACE,
                "ReadAlias",
                glib.Variant("(s)", ("login",)),
            )
            (default_path,) = call(
                owner,
                SERVICE_PATH,
                SERVICE_INTERFACE,
                "ReadAlias",
                glib.Variant("(s)", ("default",)),
            )
            if (
                not login_path.startswith("/org/freedesktop/secrets/collection/")
                or login_path == "/org/freedesktop/secrets/collection/session"
                or login_path != default_path
            ):
                raise ValueError
            (is_locked,) = call(
                owner,
                login_path,
                "org.freedesktop.DBus.Properties",
                "Get",
                glib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
            )
            if type(is_locked) is not bool:
                raise ValueError
            if not is_locked:
                (current_owner,) = call(
                    BUS_NAME,
                    BUS_PATH,
                    BUS_NAME,
                    "GetNameOwner",
                    glib.Variant("(s)", ("org.freedesktop.secrets",)),
                )
                if current_owner != owner:
                    raise ValueError
            return login_path, is_locked

        login, locked = run_stage(
            "The existing login keyring could not be verified.",
            verify_collection,
            error_cls=PermanentUnlockError,
        )
        if not locked:
            print("The existing login keyring is already unlocked.", file=stdout)
            return

        password = _read_credential(
            credential_path,
            stdin=stdin,
            monotonic=monotonic,
            uid=caller_uid,
        )

        def unlock_collection() -> None:
            nonlocal session
            (_, candidate_session) = call(
                owner,
                SERVICE_PATH,
                SERVICE_INTERFACE,
                "OpenSession",
                glib.Variant("(sv)", ("plain", glib.Variant("s", ""))),
            )
            if not isinstance(candidate_session, str) or not candidate_session.startswith(
                "/org/freedesktop/secrets/session/"
            ):
                raise ValueError
            session = candidate_session
            call(
                owner,
                SERVICE_PATH,
                "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface",
                "UnlockWithMasterPassword",
                glib.Variant(
                    "(o(oayays))",
                    (login, (session, b"", bytes(password), "text/plain; charset=utf8")),
                ),
            )
            (current_owner,) = call(
                BUS_NAME,
                BUS_PATH,
                BUS_NAME,
                "GetNameOwner",
                glib.Variant("(s)", ("org.freedesktop.secrets",)),
            )
            (current_default,) = call(
                owner,
                SERVICE_PATH,
                SERVICE_INTERFACE,
                "ReadAlias",
                glib.Variant("(s)", ("default",)),
            )
            (still_locked,) = call(
                owner,
                login,
                "org.freedesktop.DBus.Properties",
                "Get",
                glib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
            )
            if current_owner != owner or current_default != login or still_locked is not False:
                raise ValueError

        run_stage(
            "The existing login keyring could not be unlocked.",
            unlock_collection,
            error_cls=PermanentUnlockError,
        )
        print("The existing login keyring is unlocked.", file=stdout)
    finally:
        password[:] = b"\0" * len(password)
        if connection is not None:
            if session is not None:
                try:
                    connection.call_sync(
                        owner,
                        session,
                        "org.freedesktop.Secret.Session",
                        "Close",
                        None,
                        None,
                        flags,
                        1000,
                        None,
                    )
                except Exception:
                    pass
            try:
                _run_with_timeout(gio, 2, connection.close_sync)
            except Exception:
                pass


def main(argv: list[str] | None = None) -> int:
    args = sys.argv if argv is None else argv
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if len(args) > 2:
        print("Usage: unlock-keyring.py [credential-file]", file=sys.stderr)
        return 1

    try:
        from gi.repository import Gio, GLib

        address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    except Exception:
        print("Could not connect to the existing user session bus.", file=sys.stderr)
        return 1

    credential_path = Path(args[1]) if len(args) == 2 else None
    try:
        unlock_keyring(
            credential_path,
            gio=Gio,
            glib=GLib,
            bus_address=address,
            stdin=sys.stdin,
            stdout=sys.stdout,
        )
        return 0
    except UnlockError as error:
        print(str(error), file=sys.stderr)
        return error.exit_code
    except Exception:
        print("The existing login keyring could not be unlocked.", file=sys.stderr)
        return EXIT_TRANSIENT


if __name__ == "__main__":
    sys.exit(main())
