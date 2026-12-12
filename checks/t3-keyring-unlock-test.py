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
    def __init__(self, name, message="fixture remote error", *, domain=None, code=None):
        super().__init__(message)
        self.remote_name = name
        self.domain = domain
        self.code = code

    def matches(self, domain, code):
        return self.domain == domain and self.code == code


BUS_ADDRESS = "unix:path=/fixture-only/bus"
NO_AUTO_START = 1


class FakeBus:
    """The only owner may unlock one existing collection; other effects fail."""

    def __init__(self):
        self.owner = ":1.42"
        self.initial_owner = self.owner
        self.login = "/org/freedesktop/secrets/collection/login"
        self.default = self.login
        self.session = "/org/freedesktop/secrets/session/s1"
        self.uid = os.getuid()
        self.locked = True
        self.password = b"fixture-secret-only"
        self.owner_available_at = 0
        self.verification_delay = 0
        self.remote_failure = None
        self.fail_after_unlock = None
        self.calls = []
        self.connected = False
        self.closed = False
        self.now = 0

    def call_sync(self, destination, path, interface, method, parameters,
                  reply_type, flags, timeout, cancellable):
        assert flags == NO_AUTO_START
        self.calls.append((destination, path, interface, method, parameters))
        args = parameters.unpack() if parameters is not None else ()
        if destination == "org.freedesktop.DBus":
            assert path == "/org/freedesktop/DBus"
            if method == "GetNameOwner":
                assert args == ("org.freedesktop.secrets",)
                if self.remote_failure:
                    raise BusError(self.remote_failure, self.password.decode())
                if self.now < self.owner_available_at:
                    raise BusError("org.freedesktop.DBus.Error.NameHasNoOwner")
                return Variant("(s)", (self.owner,))
            if method == "GetConnectionUnixUser":
                assert args == (self.owner,)
                self.sleep(self.verification_delay)
                return Variant("(u)", (self.uid,))
        assert destination == self.initial_owner, "all secret calls must pin the original owner"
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
            assert address == BUS_ADDRESS
            self.connected = True
            return self

        return types.SimpleNamespace(
            Cancellable=Cancellable,
            DBusCallFlags=types.SimpleNamespace(NO_AUTO_START=1),
            DBusConnectionFlags=types.SimpleNamespace(
                AUTHENTICATION_CLIENT=1, MESSAGE_BUS_CONNECTION=2
            ),
            DBusConnection=types.SimpleNamespace(new_for_address_sync=connect),
            DBusError=types.SimpleNamespace(get_remote_error=lambda error: error.remote_name),
            IOErrorEnum=types.SimpleNamespace(TIMED_OUT=24, CANCELLED=19),
            io_error_quark=lambda: "g-io-error-quark",
        )

    def sleep(self, seconds):
        self.now += seconds

    def methods(self):
        return [call[3] for call in self.calls]


class UnlockTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="t3-keyring-fixture-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)

    def write_credential(self, data: bytes, *, mode: int = 0o400, name: str = "credential") -> Path:
        path = self.root / name
        if path.exists() or path.is_symlink():
            path.unlink()
        path.write_bytes(data)
        path.chmod(mode)
        return path

    def run_program(self, bus, *, credential_path: Path | None = None, stdin: bytes = b""):
        with tempfile.TemporaryFile() as input_file:
            input_file.write(stdin)
            input_file.seek(0)
            return self.run_with_input(bus, input_file, credential_path=credential_path)

    def run_with_input(self, bus, input_file, *, credential_path: Path | None = None):
        glib = types.SimpleNamespace(Variant=Variant, Error=BusError)
        stdout = io.StringIO()
        try:
            program.unlock_keyring(
                credential_path,
                gio=bus.gio(),
                glib=glib,
                bus_address=BUS_ADDRESS,
                stdin=input_file,
                monotonic=lambda: bus.now,
                sleep=bus.sleep,
                stdout=stdout,
            )
            code, err = 0, ""
        except program.UnlockError as error:
            code, err = error.exit_code, str(error)
        if bus.connected:
            self.assertTrue(bus.closed, "owned bus connection must close")
        return code, stdout.getvalue(), err

    def test_stdin_password(self):
        bus = FakeBus()
        self.assertEqual(self.run_program(bus, stdin=bus.password)[0], 0)
        self.assertFalse(bus.locked)
        self.assertEqual(bus.methods().count("UnlockWithMasterPassword"), 1)

    def test_interactive_input_is_rejected_before_reading(self):
        bus = FakeBus()
        with tempfile.TemporaryFile() as terminal:
            terminal.write(bus.password + b"\n")
            terminal.seek(0)
            with mock.patch.object(terminal, "isatty", return_value=True):
                self.assertEqual(self.run_with_input(bus, terminal)[0], program.EXIT_CONFIG)
            self.assertEqual(terminal.tell(), 0)
            self.assertNotIn("OpenSession", bus.methods())

    def test_utf8_spaces_and_maximum_password_are_preserved(self):
        for index, value in enumerate(["  비공개 시험 암호  ".encode(), b"x" * 4096]):
            with self.subTest(size=len(value)):
                bus = FakeBus()
                bus.password = value
                cred = self.write_credential(value + b"\n", name=f"cred-{index}")
                self.assertEqual(self.run_program(bus, credential_path=cred)[0], 0)
                self.assertFalse(bus.locked)
                self.assertEqual(bus.methods().count("UnlockWithMasterPassword"), 1)

    def test_wrong_password_is_not_retried_and_session_closes(self):
        bus = FakeBus()
        cred = self.write_credential(b"wrong-fixture-password")
        code, out, error = self.run_program(bus, credential_path=cred)
        self.assertEqual(code, program.EXIT_CONFIG)
        combined = out + error
        self.assertNotIn("wrong-fixture-password", combined)
        self.assertNotIn(bus.password.decode(), combined)
        self.assertEqual(bus.methods().count("UnlockWithMasterPassword"), 1)
        self.assertEqual(bus.methods().count("Close"), 1)

    def test_other_default_and_ephemeral_session_fail(self):
        cred = self.write_credential(b"fixture-secret-only\n")
        for default in ["/", "/org/freedesktop/secrets/collection/other", "/org/freedesktop/secrets/collection/session"]:
            with self.subTest(default=default):
                bus = FakeBus()
                bus.default = default
                self.assertEqual(self.run_program(bus, credential_path=cred)[0], program.EXIT_CONFIG)
                self.assertNotIn("OpenSession", bus.methods())
        bus = FakeBus()
        bus.login = bus.default = "/org/freedesktop/secrets/collection/session"
        self.assertEqual(self.run_program(bus, credential_path=cred)[0], program.EXIT_CONFIG)

    def test_wrong_uid_fails_before_reading_password(self):
        bus = FakeBus()
        bus.uid += 1
        with tempfile.TemporaryFile() as credential:
            credential.write(bus.password + b"\n")
            credential.seek(0)
            self.assertEqual(self.run_with_input(bus, credential)[0], 78)
            self.assertEqual(credential.tell(), 0)
        self.assertNotIn("OpenSession", bus.methods())

    def test_absent_owner_times_out_without_autostart(self):
        bus = FakeBus()
        bus.owner_available_at = float("inf")
        cred = self.write_credential(bus.password + b"\n")
        self.assertEqual(self.run_program(bus, credential_path=cred)[0], 1)
        self.assertGreater(bus.now, 0)
        self.assertLessEqual(bus.now, 120)
        self.assertNotIn("OpenSession", bus.methods())

    def test_other_dbus_errors_fail_immediately_and_are_redacted(self):
        bus = FakeBus()
        bus.password = b"leaked-fixture-secret"
        bus.remote_failure = "org.freedesktop.DBus.Error.AccessDenied"
        cred = self.write_credential(bus.password + b"\n")
        code, out, err = self.run_program(bus, credential_path=cred)
        self.assertEqual(code, program.EXIT_TRANSIENT)
        self.assertEqual(bus.now, 0)
        self.assertNotIn("leaked-fixture-secret", out + err)

    def test_invalid_credentials_never_open_a_session(self):
        for index, value in enumerate([b"", b"\n", b"\xff", b"embedded\nnewline", b"nul\0byte", b"crlf\r\n", b"two\n\n", b"x" * 4097]):
            with self.subTest(size=len(value)):
                bus = FakeBus()
                cred = self.write_credential(value, name=f"bad-{index}")
                self.assertEqual(self.run_program(bus, credential_path=cred)[0], program.EXIT_CONFIG)
                self.assertNotIn("OpenSession", bus.methods())

    def test_permissions_symlinks_and_non_regular_files_are_rejected(self):
        permissive = self.write_credential(b"fixture-secret-only\n", mode=0o640, name="permissive")
        self.assertEqual(self.run_program(FakeBus(), credential_path=permissive)[0], program.EXIT_CONFIG)

        target = self.write_credential(b"fixture-secret-only", name="other")
        symlink_path = self.root / "symlink"
        symlink_path.symlink_to(target)
        self.assertEqual(self.run_program(FakeBus(), credential_path=symlink_path)[0], program.EXIT_CONFIG)

        fifo_path = self.root / "fifo"
        os.mkfifo(fifo_path, mode=0o600)
        bus = FakeBus()
        # Buffer a valid password inside the FIFO so removing the regular-file
        # guard would actually read and unlock; verify rejection before reading.
        fifo_fd = os.open(fifo_path, os.O_RDWR | os.O_NONBLOCK)
        try:
            payload = bus.password + b"\n"
            os.write(fifo_fd, payload)
            self.assertEqual(self.run_program(bus, credential_path=fifo_path)[0], program.EXIT_CONFIG)
            self.assertNotIn("OpenSession", bus.methods())
            self.assertEqual(os.read(fifo_fd, len(payload) + 16), payload)
        finally:
            os.close(fifo_fd)

    def test_owner_default_and_locked_postconditions_are_checked(self):
        cred = self.write_credential(b"fixture-secret-only\n")
        for change in ["owner", "default", "locked"]:
            with self.subTest(change=change):
                bus = FakeBus()
                bus.fail_after_unlock = change
                self.assertEqual(self.run_program(bus, credential_path=cred)[0], program.EXIT_CONFIG)
                self.assertEqual(bus.methods().count("UnlockWithMasterPassword"), 1)
                self.assertEqual(bus.methods().count("Close"), 1)

    def test_invalid_open_session_path_does_not_call_close(self):
        bus = FakeBus()
        bus.session = "/invalid/session/path"
        cred = self.write_credential(bus.password + b"\n")
        code, _, _ = self.run_program(bus, credential_path=cred)
        self.assertEqual(code, program.EXIT_CONFIG)
        self.assertIn("OpenSession", bus.methods())
        self.assertNotIn("Close", bus.methods())

    def test_extra_cli_arguments_fail_before_connecting_bus(self):
        cred = self.write_credential(b"fixture-secret-only\n")
        result = subprocess.run(
            [sys.executable, str(source), str(cred), "--extra"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("Usage:", result.stderr)

    def test_programming_errors_propagate_out_of_unlock_keyring(self):
        class BuggyBus(FakeBus):
            def call_sync(self, *args, **kwargs):
                raise AssertionError("contract check failed")

        bus = BuggyBus()
        with self.assertRaisesRegex(AssertionError, "contract check failed"):
            self.run_program(bus, stdin=bus.password)
        self.assertTrue(bus.closed, "owned bus connection must close on unexpected error")

    def test_malformed_reply_arity_fails_as_stage_error(self):
        class ShortReplyBus(FakeBus):
            def call_sync(self, destination, path, interface, method, parameters, *rest):
                if method == "ReadAlias":
                    return Variant("()", ())
                return super().call_sync(destination, path, interface, method, parameters, *rest)

        bus = ShortReplyBus()
        code, _, _ = self.run_program(bus, stdin=bus.password)
        self.assertEqual(code, program.EXIT_CONFIG)
        self.assertNotIn("OpenSession", bus.methods())

    def test_transient_dbus_timeout_during_verify_or_unlock_exits_transient_not_config(self):
        for fail_method, exc, expected_code in (
            ("ReadAlias", BusError("org.freedesktop.DBus.Error.NoReply", "timed out"), program.EXIT_TRANSIENT),
            ("ReadAlias", BusError(None, "io timed out", domain="g-io-error-quark", code=24), program.EXIT_TRANSIENT),
            ("ReadAlias", BusError(None, "dbus spawn config invalid", domain="g-dbus-error-quark", code=24), program.EXIT_CONFIG),
            ("UnlockWithMasterPassword", TimeoutError("deadline expired"), program.EXIT_TRANSIENT),
        ):
            with self.subTest(method=fail_method, domain=getattr(exc, "domain", None), exc=type(exc).__name__):
                class TimeoutBus(FakeBus):
                    def call_sync(self, destination, path, interface, method, parameters, *rest):
                        if method == fail_method:
                            raise exc
                        return super().call_sync(destination, path, interface, method, parameters, *rest)

                bus = TimeoutBus()
                code, _, _ = self.run_program(bus, stdin=bus.password)
                self.assertEqual(code, expected_code)

    def test_slow_owner_wait_does_not_starve_post_wait_verify_and_unlock(self):
        bus = FakeBus()
        bus.owner_available_at = 119
        bus.verification_delay = 2
        code, out, _ = self.run_program(bus, stdin=bus.password)
        self.assertGreater(bus.now, 120)
        self.assertEqual(code, 0)
        self.assertFalse(bus.locked)
        self.assertEqual(bus.methods().count("UnlockWithMasterPassword"), 1)
        self.assertIn("unlocked", out)


@contextlib.contextmanager
def running_fixture_keyring(keyring, *, unlock_password: bytes | None):
    """Own one newly created daemon and close bus/process cleanly on exit."""
    from gi.repository import Gio, GLib

    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    daemon = None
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

    def locked(owner, login):
        return call(
            owner, login, "org.freedesktop.DBus.Properties", "Get",
            GLib.Variant("(ss)", ("org.freedesktop.Secret.Collection", "Locked")),
        )[0]

    try:
        arguments = [
            keyring, "--foreground", "--components=secrets",
            "--control-directory=" + os.environ["GNOME_KEYRING_CONTROL"],
        ]
        if unlock_password is not None:
            arguments.append("--unlock")
        daemon = subprocess.Popen(
            arguments, stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        if unlock_password is not None:
            daemon.stdin.write(unlock_password)
        daemon.stdin.close()
        owner = None
        login = None
        ready_until = time.monotonic() + 10
        while time.monotonic() < ready_until:
            try:
                owner = current_owner()
                (login,) = call(
                    owner, service, "org.freedesktop.Secret.Service", "ReadAlias",
                    GLib.Variant("(s)", ("login",)),
                )
                if unlock_password is None or login != "/":
                    break
            except GLib.Error:
                pass
            assert daemon.poll() is None, "fixture daemon exited before readiness"
            time.sleep(0.1)
        else:
            raise AssertionError("fixture daemon did not become ready")

        def run_unlock(credential, expected, *, forbidden=()):
            result = subprocess.run(
                [sys.executable, str(source), str(credential)],
                capture_output=True, timeout=12,
            )
            assert result.returncode == expected, (
                "fixture unlock returned an unexpected status: " + str(result.returncode)
            )
            output = result.stdout + result.stderr
            if unlock_password is not None:
                assert unlock_password not in output
            for secret in forbidden:
                assert secret not in output
            assert current_owner() == owner, "unlock replaced the existing D-Bus owner"
            assert daemon.poll() is None, "unlock replaced or stopped the fixture daemon"

        yield types.SimpleNamespace(
            owner=owner,
            login=login,
            service=service,
            call=call,
            locked=lambda: locked(owner, login),
            run=run_unlock,
        )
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


def run_missing_login_case(keyring):
    credential = Path(os.environ["HOME"]).parent / "fixture.credential"
    credential.write_bytes(b"private-bus-fixture-only-password\n")
    credential.chmod(0o400)
    with running_fixture_keyring(keyring, unlock_password=None) as env:
        assert env.login == "/", "missing-collection fixture unexpectedly has a login"
        env.run(credential, program.EXIT_CONFIG, forbidden=(b"private-bus-fixture-only-password",))
        assert not (Path(os.environ["XDG_DATA_HOME"]) / "keyrings/login.keyring").exists()
        print("PASS: private bus rejects missing login without creating a keyring")


def run_existing_login_case(keyring):
    from gi.repository import GLib

    password = b"private-bus-fixture-only-password"
    fixture_root = Path(os.environ["HOME"]).parent
    credential = fixture_root / "fixture.credential"
    credential.write_bytes(password + b"\n")
    credential.chmod(0o400)
    wrong = fixture_root / "wrong.credential"
    wrong.write_bytes(b"wrong-private-fixture")
    wrong.chmod(0o400)

    with running_fixture_keyring(keyring, unlock_password=password) as env:
        assert env.locked() is False, "initial fixture keyring must be unlocked"
        env.call(
            env.owner, env.service, "org.freedesktop.Secret.Service", "Lock",
            GLib.Variant("(ao)", ([env.login],)),
        )
        assert env.locked() is True, "fixture keyring must lock before testing"
        env.run(wrong, program.EXIT_CONFIG, forbidden=(b"wrong-private-fixture",))
        assert env.locked() is True, "wrong password unlocked the collection"
        env.run(credential, 0)
        assert env.locked() is False, "correct password did not unlock the collection"
        env.run(fixture_root / "does-not-exist", 0)
        print("PASS: private bus wrong password, correct password, unlocked no-op; daemon unchanged")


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
        if sys.argv[4] == "existing":
            run_existing_login_case(sys.argv[3])
        else:
            run_missing_login_case(sys.argv[3])
    elif len(sys.argv) > 2 and sys.argv[2] == "--integration":
        integration(sys.argv[3], sys.argv[4])
    else:
        unittest.main(argv=[sys.argv[0]])
