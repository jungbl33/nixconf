"""Unlock Orion's existing login keyring without replacing its daemon.

The optional argument names an agenix-provisioned password file; otherwise read stdin.
This uses GNOME Keyring's internal unlock method from the host package.
It never creates a collection, changes aliases, or starts a Secret Service.
"""

from __future__ import annotations

import contextlib
import os
from pathlib import Path
import resource
import select
import stat
import sys
import threading
import time
from collections.abc import Callable, Iterator
from typing import IO

SERVICE_PATH = "/org/freedesktop/secrets"
SERVICE_INTERFACE = "org.freedesktop.Secret.Service"
BUS_NAME = "org.freedesktop.DBus"
BUS_PATH = "/org/freedesktop/DBus"
EXIT_TRANSIENT = 1
EXIT_CONFIG = 78
TRANSIENT_DBUS_ERRORS = frozenset(
    {
        "org.freedesktop.DBus.Error.NoReply",
        "org.freedesktop.DBus.Error.Timeout",
        "org.freedesktop.DBus.Error.TimedOut",
        "org.freedesktop.DBus.Error.ServiceUnknown",
        "org.freedesktop.DBus.Error.NameHasNoOwner",
    }
)


class UnlockError(Exception):
    """Safe, redacted operator-facing failure from one unlock phase."""

    exit_code: int = EXIT_TRANSIENT


class TransientUnlockError(UnlockError):
    """Retryable failure while waiting for the session bus or keyring service."""

    exit_code: int = EXIT_TRANSIENT


class PermanentUnlockError(UnlockError):
    """Non-retryable credential, collection, or policy failure requiring repair."""

    exit_code: int = EXIT_CONFIG


class _ProtocolError(Exception):
    """Malformed D-Bus reply shape translated at the stage boundary."""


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
                    raise PermanentUnlockError(
                        "The keyring credential is unavailable or invalid."
                    )
                while len(password) <= 4097:
                    chunk = os.read(descriptor, 4098 - len(password))
                    if not chunk:
                        break
                    password.extend(chunk)
            finally:
                os.close(descriptor)
        else:
            if getattr(stdin, "closed", False):
                raise PermanentUnlockError(
                    "The keyring credential is unavailable or invalid."
                )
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
            raise PermanentUnlockError(
                "The keyring credential is unavailable or invalid."
            )
        password.decode("utf-8", errors="strict")
        return password
    except (OSError, TimeoutError, UnicodeDecodeError, PermanentUnlockError):
        password[:] = b"\0" * len(password)
        raise PermanentUnlockError("The keyring credential is unavailable or invalid.") from None
    except BaseException:
        password[:] = b"\0" * len(password)
        raise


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
    wait_deadline = monotonic() + 120
    flags = gio.DBusCallFlags.NO_AUTO_START

    def is_transient_glib_error(error: Exception) -> bool:
        remote_name = gio.DBusError.get_remote_error(error)
        if remote_name in TRANSIENT_DBUS_ERRORS:
            return True
        io_error_enum = getattr(gio, "IOErrorEnum", None)
        io_quark_fn = getattr(gio, "io_error_quark", None)
        matches = getattr(error, "matches", None)
        if io_error_enum is not None and callable(io_quark_fn) and callable(matches):
            io_quark = io_quark_fn()
            for code in (
                getattr(io_error_enum, "TIMED_OUT", None),
                getattr(io_error_enum, "CANCELLED", None),
            ):
                if code is not None and matches(io_quark, code):
                    return True
        return False

    @contextlib.contextmanager
    def stage(
        failure_message: str,
        *,
        error_cls: type[UnlockError],
    ) -> Iterator[None]:
        try:
            yield
        except UnlockError:
            raise
        except TimeoutError:
            # Timeouts remain retryable (exit 1) even inside permanent-error stages
            # so slow boots never trigger systemd's RestartPreventExitStatus=78.
            raise TransientUnlockError(failure_message) from None
        except glib.Error as error:
            # Remote errors and credential values must never reach logs or traceback.
            target_cls = TransientUnlockError if is_transient_glib_error(error) else error_cls
            raise target_cls(failure_message) from None
        except _ProtocolError:
            raise error_cls(failure_message) from None

    with stage(
        "Could not connect to the existing user session bus.",
        error_cls=TransientUnlockError,
    ):
        connection = _run_with_timeout(
            gio,
            5,
            lambda cancellable: gio.DBusConnection.new_for_address_sync(
                bus_address,
                gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                | gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
                None,
                cancellable,
            ),
        )

    def call(
        destination,
        path,
        interface,
        method,
        parameters,
        *,
        arity: int,
        deadline: float,
    ) -> tuple[object, ...]:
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
        unpacked = result.unpack()
        if not isinstance(unpacked, tuple) or len(unpacked) != arity:
            raise _ProtocolError
        return unpacked

    try:
        with stage(
            "The existing keyring service did not become available.",
            error_cls=TransientUnlockError,
        ):
            while True:
                try:
                    (resolved_owner,) = call(
                        BUS_NAME,
                        BUS_PATH,
                        BUS_NAME,
                        "GetNameOwner",
                        glib.Variant("(s)", ("org.freedesktop.secrets",)),
                        arity=1,
                        deadline=wait_deadline,
                    )
                    if not isinstance(resolved_owner, str) or not resolved_owner:
                        raise _ProtocolError
                    owner = resolved_owner
                    break
                except glib.Error as error:
                    if (
                        gio.DBusError.get_remote_error(error)
                        != "org.freedesktop.DBus.Error.NameHasNoOwner"
                    ):
                        raise
                    remaining = wait_deadline - monotonic()
                    if remaining <= 0:
                        raise TimeoutError from None
                    sleep(min(0.25, remaining))

        # Grant post-wait verification and unlock calls their own bounded budget
        # so claiming the bus near the end of wait_deadline cannot starve them.
        op_deadline = monotonic() + 15

        verify_failure = "The existing login keyring could not be verified."
        with stage(verify_failure, error_cls=PermanentUnlockError):
            (owner_uid,) = call(
                BUS_NAME,
                BUS_PATH,
                BUS_NAME,
                "GetConnectionUnixUser",
                glib.Variant("(s)", (owner,)),
                arity=1,
                deadline=op_deadline,
            )
            if type(owner_uid) is not int or owner_uid != caller_uid:
                raise PermanentUnlockError(verify_failure)
            (login,) = call(
                owner,
                SERVICE_PATH,
                SERVICE_INTERFACE,
                "ReadAlias",
                glib.Variant("(s)", ("login",)),
                arity=1,
                deadline=op_deadline,
            )
            (default_path,) = call(
                owner,
                SERVICE_PATH,
                SERVICE_INTERFACE,
                "ReadAlias",
                glib.Variant("(s)", ("default",)),
                arity=1,
                deadline=op_deadline,
            )
            if (
                not isinstance(login, str)
                or not isinstance(default_path, str)
                or not login.startswith("/org/freedesktop/secrets/collection/")
                or login == "/org/freedesktop/secrets/collection/session"
                or login != default_path
            ):
                raise PermanentUnlockError(verify_failure)
            (locked,) = call(
                owner,
                login,
                "org.freedesktop.DBus.Properties",
                "Get",
                glib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
                arity=1,
                deadline=op_deadline,
            )
            if type(locked) is not bool:
                raise PermanentUnlockError(verify_failure)
            if not locked:
                (current_owner,) = call(
                    BUS_NAME,
                    BUS_PATH,
                    BUS_NAME,
                    "GetNameOwner",
                    glib.Variant("(s)", ("org.freedesktop.secrets",)),
                    arity=1,
                    deadline=op_deadline,
                )
                if current_owner != owner:
                    raise PermanentUnlockError(verify_failure)

        if not locked:
            print("The existing login keyring is already unlocked.", file=stdout)
            return

        password = _read_credential(
            credential_path,
            stdin=stdin,
            monotonic=monotonic,
            uid=caller_uid,
        )
        try:
            unlock_failure = "The existing login keyring could not be unlocked."
            with stage(unlock_failure, error_cls=PermanentUnlockError):
                (_, session) = call(
                    owner,
                    SERVICE_PATH,
                    SERVICE_INTERFACE,
                    "OpenSession",
                    glib.Variant("(sv)", ("plain", glib.Variant("s", ""))),
                    arity=2,
                    deadline=op_deadline,
                )
                if not isinstance(session, str) or not session.startswith(
                    "/org/freedesktop/secrets/session/"
                ):
                    raise PermanentUnlockError(unlock_failure)
                try:
                    call(
                        owner,
                        SERVICE_PATH,
                        "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface",
                        "UnlockWithMasterPassword",
                        glib.Variant(
                            "(o(oayays))",
                            (login, (session, b"", bytes(password), "text/plain; charset=utf8")),
                        ),
                        arity=0,
                        deadline=op_deadline,
                    )
                    (current_owner,) = call(
                        BUS_NAME,
                        BUS_PATH,
                        BUS_NAME,
                        "GetNameOwner",
                        glib.Variant("(s)", ("org.freedesktop.secrets",)),
                        arity=1,
                        deadline=op_deadline,
                    )
                    (current_default,) = call(
                        owner,
                        SERVICE_PATH,
                        SERVICE_INTERFACE,
                        "ReadAlias",
                        glib.Variant("(s)", ("default",)),
                        arity=1,
                        deadline=op_deadline,
                    )
                    (still_locked,) = call(
                        owner,
                        login,
                        "org.freedesktop.DBus.Properties",
                        "Get",
                        glib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
                        arity=1,
                        deadline=op_deadline,
                    )
                    if current_owner != owner or current_default != login or still_locked is not False:
                        raise PermanentUnlockError(unlock_failure)
                finally:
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
                    except glib.Error:
                        pass

            print("The existing login keyring is unlocked.", file=stdout)
        finally:
            password[:] = b"\0" * len(password)
    finally:
        try:
            _run_with_timeout(gio, 2, connection.close_sync)
        except glib.Error:
            pass


def main(argv: list[str] | None = None) -> int:
    args = sys.argv if argv is None else argv
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if len(args) > 2:
        print("Usage: unlock-keyring.py [credential-file]", file=sys.stderr)
        return 1

    try:
        from gi.repository import Gio, GLib
    except ImportError:
        print("PyGObject (gi.repository) is unavailable.", file=sys.stderr)
        return EXIT_CONFIG

    address = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
    if not address.strip():
        print("Could not connect to the existing user session bus.", file=sys.stderr)
        return EXIT_TRANSIENT

    credential_path = Path(args[1]) if len(args) == 2 else None
    try:
        unlock_keyring(
            credential_path,
            gio=Gio,
            glib=GLib,
            bus_address=address,
            stdin=sys.stdin.buffer,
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
