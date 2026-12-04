"""Unlock Orion's existing login keyring without replacing its daemon.

The optional argument names an agenix-provisioned password file; otherwise read stdin.
This uses GNOME Keyring's internal unlock method from the host package.
It never creates a collection, changes aliases, or starts a Secret Service.
"""

import os
from pathlib import Path
import resource
import select
import stat
import sys
import threading
import time


def main() -> int:
    from gi.repository import Gio, GLib

    connection = None
    session = None
    owner = None
    password = bytearray()
    failure = "Could not connect to the existing user session bus."
    deadline = time.monotonic() + 120
    service_path = "/org/freedesktop/secrets"
    service_interface = "org.freedesktop.Secret.Service"
    bus_name = "org.freedesktop.DBus"
    bus_path = "/org/freedesktop/DBus"
    flags = Gio.DBusCallFlags.NO_AUTO_START

    def call(destination, path, interface, method, parameters):
        remaining = int((deadline - time.monotonic()) * 1000)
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

    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if len(sys.argv) > 2:
        print("Usage: unlock-keyring.py [credential-file]", file=sys.stderr)
        return 1

    try:
        # region Connect to the existing bus with a bounded handshake
        address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
        cancellable = Gio.Cancellable()
        timeout = threading.Timer(5, cancellable.cancel)
        timeout.daemon = True
        timeout.start()
        try:
            connection = Gio.DBusConnection.new_for_address_sync(
                address,
                Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
                None,
                cancellable,
            )
        finally:
            timeout.cancel()
            timeout.join()
        # endregion

        # region Pin the existing owner and its persistent login collection
        failure = "The existing keyring service did not become available."
        while True:
            try:
                (owner,) = call(
                    bus_name,
                    bus_path,
                    bus_name,
                    "GetNameOwner",
                    GLib.Variant("(s)", ("org.freedesktop.secrets",)),
                )
                break
            except GLib.Error as error:
                if (
                    Gio.DBusError.get_remote_error(error)
                    != "org.freedesktop.DBus.Error.NameHasNoOwner"
                ):
                    raise
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError from None
                time.sleep(min(0.25, remaining))

        failure = "The existing login keyring could not be verified."
        (owner_uid,) = call(
            bus_name, bus_path, bus_name, "GetConnectionUnixUser",
            GLib.Variant("(s)", (owner,)),
        )
        if owner_uid != os.getuid():
            raise ValueError
        (login,) = call(
            owner, service_path, service_interface, "ReadAlias",
            GLib.Variant("(s)", ("login",)),
        )
        (default,) = call(
            owner, service_path, service_interface, "ReadAlias",
            GLib.Variant("(s)", ("default",)),
        )
        if (
            not login.startswith("/org/freedesktop/secrets/collection/")
            or login == "/org/freedesktop/secrets/collection/session"
            or login != default
        ):
            raise ValueError
        (locked,) = call(
            owner, login, "org.freedesktop.DBus.Properties", "Get",
            GLib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
        )
        if type(locked) is not bool:
            raise ValueError
        if not locked:
            (current_owner,) = call(
                bus_name, bus_path, bus_name, "GetNameOwner",
                GLib.Variant("(s)", ("org.freedesktop.secrets",)),
            )
            if current_owner != owner:
                raise ValueError
            print("The existing login keyring is already unlocked.")
            return 0
        # endregion

        # region Read only the credential needed for a locked collection
        failure = "The keyring credential is unavailable or invalid."
        if len(sys.argv) == 2:
            descriptor = os.open(
                Path(sys.argv[1]),
                os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK,
            )
            try:
                metadata = os.fstat(descriptor)
                if (
                    not stat.S_ISREG(metadata.st_mode)
                    or metadata.st_uid not in (0, os.getuid())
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
            input_deadline = time.monotonic() + 5
            while len(password) <= 4097:
                remaining = input_deadline - time.monotonic()
                if remaining <= 0 or not select.select([sys.stdin], [], [], remaining)[0]:
                    raise TimeoutError
                value = os.read(sys.stdin.fileno(), 4098 - len(password))
                if not value:
                    break
                password.extend(value)
        if password.endswith(b"\n"):
            del password[-1:]
        if not password or len(password) > 4096 or any(c in password for c in (0, 10, 13)):
            raise ValueError
        password.decode("utf-8", errors="strict")
        # endregion

        # region Unlock one existing collection without changing its identity
        failure = "The existing login keyring could not be unlocked."
        (_, candidate_session) = call(
            owner, service_path, service_interface, "OpenSession",
            GLib.Variant("(sv)", ("plain", GLib.Variant("s", ""))),
        )
        if not isinstance(candidate_session, str) or not candidate_session.startswith(
            "/org/freedesktop/secrets/session/"
        ):
            raise ValueError
        session = candidate_session
        call(
            owner,
            service_path,
            "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface",
            "UnlockWithMasterPassword",
            GLib.Variant(
                "(o(oayays))",
                (login, (session, b"", bytes(password), "text/plain; charset=utf8")),
            ),
        )
        (current_owner,) = call(
            bus_name, bus_path, bus_name, "GetNameOwner",
            GLib.Variant("(s)", ("org.freedesktop.secrets",)),
        )
        (current_default,) = call(
            owner, service_path, service_interface, "ReadAlias",
            GLib.Variant("(s)", ("default",)),
        )
        (locked,) = call(
            owner, login, "org.freedesktop.DBus.Properties", "Get",
            GLib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
        )
        if current_owner != owner or current_default != login or locked is not False:
            raise ValueError
        print("The existing login keyring is unlocked.")
        return 0
        # endregion
    except Exception:
        # Remote errors and credential values must never reach logs or traceback.
        print(failure, file=sys.stderr)
        return 1
    finally:
        password[:] = b"\0" * len(password)
        if connection is not None:
            if session is not None:
                try:
                    connection.call_sync(
                        owner, session, "org.freedesktop.Secret.Session", "Close",
                        None, None, flags, 1000, None,
                    )
                except Exception:
                    pass
            try:
                cancellable = Gio.Cancellable()
                timeout = threading.Timer(2, cancellable.cancel)
                timeout.daemon = True
                timeout.start()
                try:
                    connection.close_sync(cancellable)
                finally:
                    timeout.cancel()
                    timeout.join()
            except Exception:
                pass


if __name__ == "__main__":
    sys.exit(main())
