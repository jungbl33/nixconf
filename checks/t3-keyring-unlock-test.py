"""Exercise the keyring unlock command with a fake session bus and fixture files.

Pass the source path as the first argument when its repository location differs.
No existing bus, keyring, credential, or system service is accessed.
"""

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest import mock


source = (
    Path(sys.argv[1])
    if len(sys.argv) > 1
    else Path(__file__).resolve().parents[1] / "hosts/orion/t3/unlock-keyring.py"
).resolve()
specification = importlib.util.spec_from_file_location("unlock_keyring", source)
program = importlib.util.module_from_spec(specification)
specification.loader.exec_module(program)


class Variant:
    def __init__(self, signature, value):
        self.signature = signature
        self.value = value

    def unpack(self):
        def unpack(value):
            if isinstance(value, Variant):
                return unpack(value.value)
            if isinstance(value, tuple):
                return tuple(unpack(item) for item in value)
            return value

        return unpack(self.value)


class BusError(Exception):
    def __init__(self, name, message="fixture remote error"):
        super().__init__(message)
        self.remote_name = name


class FakeBus:
    """The only owner may unlock one existing collection; other effects fail."""

    def __init__(self):
        self.owner = ":1.42"
        self.login = "/org/freedesktop/secrets/collection/login"
        self.default = self.login
        self.session = "/org/freedesktop/secrets/session/s1"
        self.uid = os.getuid()
        self.locked = True
        self.password = b"fixture-secret-only"
        self.absent = 0
        self.unavailable = False
        self.remote_failure = None
        self.fail_after_unlock = None
        self.calls = []
        self.closed = False
        self.now = 0

    def call_sync(self, destination, path, interface, method, parameters,
                  reply_type, flags, timeout, cancellable):
        assert flags == 1 and 0 < timeout <= 5000
        assert reply_type is None
        self.calls.append((destination, path, interface, method, parameters))
        args = parameters.unpack() if parameters is not None else ()
        if destination == "org.freedesktop.DBus":
            assert path == "/org/freedesktop/DBus"
            if method == "GetNameOwner":
                assert args == ("org.freedesktop.secrets",)
                if self.remote_failure:
                    raise BusError(self.remote_failure, self.password.decode())
                if self.unavailable or self.absent:
                    self.absent -= 1
                    raise BusError("org.freedesktop.DBus.Error.NameHasNoOwner")
                return Variant("(s)", (self.owner,))
            if method == "GetConnectionUnixUser":
                assert args == (self.owner,)
                return Variant("(u)", (self.uid,))
        assert destination == ":1.42", "all secret calls must pin the original owner"
        if method == "ReadAlias":
            assert path == "/org/freedesktop/secrets"
            return Variant("(o)", (self.login if args[0] == "login" else self.default,))
        if method == "Get":
            assert path == self.login
            assert args == ("org.freedesktop.Secret.Collection", "Locked")
            if self.login == "/":
                raise BusError("org.freedesktop.Secret.Error.NoSuchObject")
            return Variant("(v)", (Variant("b", self.locked),))
        if method == "OpenSession":
            assert args == ("plain", "")
            return Variant("(vo)", (Variant("s", ""), self.session))
        if method == "UnlockWithMasterPassword":
            assert interface == "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface"
            assert path == "/org/freedesktop/secrets"
            assert parameters.signature == "(o(oayays))"
            assert args[0] == self.login
            assert args[1][0] == self.session
            assert args[1][1] == b""
            assert args[1][3] == "text/plain; charset=utf8"
            if args[1][2] != self.password:
                raise BusError("org.freedesktop.Secret.Error.Denied", self.password.decode())
            self.locked = False
            if self.fail_after_unlock == "owner":
                self.owner = ":1.43"
            elif self.fail_after_unlock == "default":
                self.default = "/org/freedesktop/secrets/collection/other"
            elif self.fail_after_unlock == "locked":
                self.locked = True
            return Variant("()", ())
        if method == "Close":
            assert path == self.session
            return Variant("()", ())
        raise AssertionError("unexpected method: " + method)

    def close_sync(self, cancellable):
        self.closed = True

    def gio(self):
        class Cancellable:
            def cancel(self):
                pass

        def connect(address, flags, observer, cancellable):
            assert address == "unix:path=/fixture-only/bus" and flags == 3
            assert observer is None
            return self

        return types.SimpleNamespace(
            Cancellable=Cancellable,
            DBusCallFlags=types.SimpleNamespace(NO_AUTO_START=1),
            DBusConnectionFlags=types.SimpleNamespace(
                AUTHENTICATION_CLIENT=1, MESSAGE_BUS_CONNECTION=2
            ),
            DBusConnection=types.SimpleNamespace(new_for_address_sync=connect),
            DBusError=types.SimpleNamespace(get_remote_error=lambda error: error.remote_name),
        )

    def sleep(self, seconds):
        self.now += seconds

    def methods(self):
        return [call[3] for call in self.calls]


class UnlockTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="t3-keyring-fixture-")
        self.addCleanup(self.directory.cleanup)
        self.credential = Path(self.directory.name) / "credential"
        self.credential.write_bytes(b"fixture-secret-only\n")
        self.credential.chmod(0o400)
        self.bus = FakeBus()

    def run_program(self, *, path=True, stdin=b""):
        repository = types.ModuleType("gi.repository")
        repository.Gio = self.bus.gio()
        repository.GLib = types.SimpleNamespace(Variant=Variant, Error=BusError)
        args = ["unlock-keyring.py"]
        if path:
            args.append(str(self.credential))
        stdout, stderr = io.StringIO(), io.StringIO()
        with tempfile.TemporaryFile() as input_file:
            input_file.write(stdin)
            input_file.seek(0)
            with (
                mock.patch.dict(sys.modules, {"gi": types.ModuleType("gi"), "gi.repository": repository}),
                mock.patch.dict(os.environ, {"DBUS_SESSION_BUS_ADDRESS": "unix:path=/fixture-only/bus"}),
                mock.patch.object(sys, "argv", args),
                mock.patch.object(sys, "stdin", input_file),
                mock.patch.object(program.time, "monotonic", lambda: self.bus.now),
                mock.patch.object(program.time, "sleep", self.bus.sleep),
                mock.patch.object(program.resource, "setrlimit"),
                contextlib.redirect_stdout(stdout),
                contextlib.redirect_stderr(stderr),
            ):
                code = program.main()
        self.assertTrue(self.bus.closed, "owned bus connection must close")
        self.assertNotIn(self.bus.password.decode(), stdout.getvalue() + stderr.getvalue())
        return code, stdout.getvalue(), stderr.getvalue()

    def test_correct_password_and_one_trailing_newline(self):
        self.assertEqual(self.run_program()[0], 0)
        self.assertFalse(self.bus.locked)
        self.assertEqual(self.bus.methods().count("UnlockWithMasterPassword"), 1)
        self.assertEqual(self.bus.methods().count("Close"), 1)

    def test_stdin_password(self):
        self.assertEqual(self.run_program(path=False, stdin=self.bus.password)[0], 0)

    def test_utf8_spaces_and_maximum_password_are_preserved(self):
        for value in ["  비공개 시험 암호  ".encode(), b"x" * 4096]:
            with self.subTest(size=len(value)):
                self.bus = FakeBus()
                self.bus.password = value
                self.credential.chmod(0o600)
                self.credential.write_bytes(value + b"\n")
                self.assertEqual(self.run_program()[0], 0)

    def test_already_unlocked_does_not_read_a_credential(self):
        self.bus.locked = False
        self.credential.unlink()
        self.assertEqual(self.run_program()[0], 0)
        self.assertNotIn("OpenSession", self.bus.methods())

    def test_wrong_password_is_not_retried_and_session_closes(self):
        self.credential.chmod(0o600)
        self.credential.write_bytes(b"wrong-fixture-password")
        code, _, error = self.run_program()
        self.assertEqual(code, 1)
        self.assertNotIn("wrong-fixture-password", error)
        self.assertTrue(self.bus.locked)
        self.assertEqual(self.bus.methods().count("UnlockWithMasterPassword"), 1)
        self.assertEqual(self.bus.methods().count("Close"), 1)

    def test_missing_login_is_not_created(self):
        self.bus.login = self.bus.default = "/"
        self.assertEqual(self.run_program()[0], 1)
        self.assertNotIn("OpenSession", self.bus.methods())

    def test_other_default_and_ephemeral_session_fail(self):
        for default in ["/", "/org/freedesktop/secrets/collection/other", "/org/freedesktop/secrets/collection/session"]:
            with self.subTest(default=default):
                self.bus = FakeBus()
                self.bus.default = default
                self.assertEqual(self.run_program()[0], 1)
                self.assertNotIn("OpenSession", self.bus.methods())
        self.bus = FakeBus()
        self.bus.login = self.bus.default = "/org/freedesktop/secrets/collection/session"
        self.assertEqual(self.run_program()[0], 1)

    def test_wrong_uid_fails_before_reading_password(self):
        self.bus.uid += 1
        self.credential.unlink()
        self.assertEqual(self.run_program()[0], 1)
        self.assertNotIn("OpenSession", self.bus.methods())

    def test_waits_only_for_an_absent_owner(self):
        self.bus.absent = 2
        self.assertEqual(self.run_program()[0], 0)
        self.assertGreater(self.bus.now, 0)

    def test_absent_owner_times_out_without_autostart(self):
        self.bus.unavailable = True
        self.assertEqual(self.run_program()[0], 1)
        self.assertGreater(self.bus.now, 0)
        self.assertLessEqual(self.bus.now, 120)
        self.assertNotIn("OpenSession", self.bus.methods())

    def test_other_dbus_errors_fail_immediately_and_are_redacted(self):
        self.bus.remote_failure = "org.freedesktop.DBus.Error.AccessDenied"
        self.assertEqual(self.run_program()[0], 1)
        self.assertEqual(self.bus.now, 0)

    def test_invalid_credentials_never_open_a_session(self):
        for value in [b"", b"\n", b"\xff", b"embedded\nnewline", b"nul\0byte", b"crlf\r\n", b"two\n\n", b"x" * 4097]:
            with self.subTest(size=len(value)):
                self.bus = FakeBus()
                self.credential.chmod(0o600)
                self.credential.write_bytes(value)
                self.assertEqual(self.run_program()[0], 1)
                self.assertNotIn("OpenSession", self.bus.methods())

    def test_permissions_symlinks_and_non_regular_files_are_rejected(self):
        self.credential.chmod(0o640)
        self.assertEqual(self.run_program()[0], 1)
        self.credential.unlink()
        target = self.credential.parent / "other"
        target.write_bytes(self.bus.password)
        target.chmod(0o400)
        self.credential.symlink_to(target)
        self.bus = FakeBus()
        self.assertEqual(self.run_program()[0], 1)
        self.credential.unlink()
        os.mkfifo(self.credential, mode=0o600)
        self.bus = FakeBus()
        self.assertEqual(self.run_program()[0], 1)
        self.assertNotIn("OpenSession", self.bus.methods())

    def test_owner_default_and_locked_postconditions_are_checked(self):
        for change in ["owner", "default", "locked"]:
            with self.subTest(change=change):
                self.bus = FakeBus()
                self.bus.fail_after_unlock = change
                self.assertEqual(self.run_program()[0], 1)
                self.assertEqual(self.bus.methods().count("UnlockWithMasterPassword"), 1)
                self.assertEqual(self.bus.methods().count("Close"), 1)


def private_bus_case(keyring, case):
    """Own one newly created daemon; stdin contains only a synthetic password."""
    from gi.repository import Gio, GLib

    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    owner = None
    daemon = None
    password = b"private-bus-fixture-only-password"
    service = "/org/freedesktop/secrets"

    def call(destination, path, interface, method, parameters):
        return bus.call_sync(
            destination, path, interface, method, parameters,
            None, Gio.DBusCallFlags.NO_AUTO_START, 1000, None,
        ).unpack()

    def current_owner():
        return call(
            "org.freedesktop.DBus", "/org/freedesktop/DBus",
            "org.freedesktop.DBus", "GetNameOwner",
            GLib.Variant("(s)", ("org.freedesktop.secrets",)),
        )[0]

    def locked(login):
        return call(
            owner, login, "org.freedesktop.DBus.Properties", "Get",
            GLib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
        )[0]

    def run(credential, expected):
        result = subprocess.run(
            [sys.executable, str(source), str(credential)],
            capture_output=True, timeout=12,
        )
        assert result.returncode == expected, (
            "fixture unlock returned an unexpected status: " + str(result.returncode)
        )
        assert password not in result.stdout + result.stderr
        assert b"wrong-private-fixture" not in result.stdout + result.stderr
        assert current_owner() == owner, "unlock replaced the existing D-Bus owner"
        assert daemon.poll() is None, "unlock replaced or stopped the fixture daemon"

    try:
        arguments = [
            keyring, "--foreground", "--components=secrets",
            "--control-directory=" + os.environ["GNOME_KEYRING_CONTROL"],
        ]
        if case == "existing":
            arguments.append("--unlock")
        daemon = subprocess.Popen(
            arguments, stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        if case == "existing":
            daemon.stdin.write(password)
        daemon.stdin.close()
        ready_until = time.monotonic() + 10
        while time.monotonic() < ready_until:
            try:
                owner = current_owner()
                (login,) = call(
                    owner, service, "org.freedesktop.Secret.Service", "ReadAlias",
                    GLib.Variant("(s)", ("login",)),
                )
                if case == "missing" or login != "/":
                    break
            except GLib.Error:
                pass
            assert daemon.poll() is None, "fixture daemon exited before readiness"
            time.sleep(0.1)
        else:
            raise AssertionError("fixture daemon did not become ready")

        fixture_root = Path(os.environ["HOME"]).parent
        credential = fixture_root / "fixture.credential"
        credential.write_bytes(password + b"\n")
        credential.chmod(0o400)
        if case == "missing":
            assert login == "/", "missing-collection fixture unexpectedly has a login"
            run(credential, 1)
            assert not (Path(os.environ["XDG_DATA_HOME"]) / "keyrings/login.keyring").exists()
            print("PASS: private bus rejects missing login without creating a keyring")
            return

        assert locked(login) is False, "initial fixture keyring must be unlocked"
        run(fixture_root / "does-not-exist", 0)
        call(
            owner, service, "org.freedesktop.Secret.Service", "Lock",
            GLib.Variant("(ao)", ([login],)),
        )
        assert locked(login) is True, "fixture keyring must lock before testing"
        wrong = fixture_root / "wrong.credential"
        wrong.write_bytes(b"wrong-private-fixture")
        wrong.chmod(0o400)
        run(wrong, 1)
        assert locked(login) is True, "wrong password unlocked the collection"
        run(credential, 0)
        assert locked(login) is False, "correct password did not unlock the collection"
        run(fixture_root / "does-not-exist", 0)
        print("PASS: private bus wrong password, correct password, unlocked no-op; daemon unchanged")
    finally:
        if daemon is not None:
            if daemon.poll() is None:
                daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=5)
        bus.close_sync(None)


def integration(keyring, dbus):
    """Launch only new private buses with no inherited account/session paths."""
    for case in ["existing", "missing"]:
        with tempfile.TemporaryDirectory(prefix="t3-private-keyring-") as directory:
            root = Path(directory)
            environment = {
                "PATH": str(Path(dbus).parent) + os.pathsep + os.defpath,
                "LANG": "C.UTF-8",
            }
            for name, leaf in [
                ("HOME", "home"), ("XDG_CONFIG_HOME", "config"),
                ("XDG_DATA_HOME", "data"), ("XDG_CACHE_HOME", "cache"),
                ("XDG_RUNTIME_DIR", "runtime"),
            ]:
                path = root / leaf
                path.mkdir(mode=0o700)
                environment[name] = str(path)
            environment["GNOME_KEYRING_CONTROL"] = str(root / "runtime/keyring")
            process = subprocess.Popen(
                [dbus, "--config-file=" + str(Path(dbus).parent.parent / "share/dbus-1/session.conf"),
                 sys.executable, str(Path(__file__).resolve()), str(source),
                 "--private-bus", keyring, case],
                env=environment, cwd=root, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, start_new_session=True,
            )
            try:
                stdout, stderr = process.communicate(timeout=45)
            finally:
                if process.poll() is None:
                    os.killpg(process.pid, signal.SIGTERM)
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        os.killpg(process.pid, signal.SIGKILL)
                        process.wait(timeout=5)
            if process.returncode:
                raise AssertionError(
                    "isolated fixture failed: " + stderr.decode(errors="replace")[-1400:]
                )
            print(stdout.decode().strip())


if __name__ == "__main__":
    if len(sys.argv) > 2 and sys.argv[2] == "--private-bus":
        private_bus_case(sys.argv[3], sys.argv[4])
    elif len(sys.argv) > 2 and sys.argv[2] == "--integration":
        integration(sys.argv[3], sys.argv[4])
    else:
        unittest.main(argv=[sys.argv[0]])
