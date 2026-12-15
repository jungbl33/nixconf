"""Run directly against the source, or pass the packaged opener, Bash and aerc."""

import json
import os
import pty
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import termios
import time
from pathlib import Path

OPENER = sys.argv[1:2] or [
    sys.executable,
    str(Path(__file__).resolve().parents[1] / "home/apps/aerc-open-mail.py"),
]
BASH = sys.argv[2] if len(sys.argv) > 2 else shutil.which("bash")
VIEW = [":view-uid", "-a", "Fastmail", "-f", "Inbox", "--"]


def stub(path, body):
    path.write_text(f"#!{BASH}\n{body}\n")
    path.chmod(0o755)


def listen(root):
    server = socket.socket(socket.AF_UNIX)
    server.settimeout(4)
    server.bind(str(root / "aerc.sock"))
    server.listen()
    return server


def reply(server, arguments, response=b'{"error":""}\n'):
    conn, _ = server.accept()
    with conn, conn.makefile("rb") as reader:
        conn.settimeout(2)
        request = json.loads(reader.readline())
        assert request["arguments"] == arguments, request
        conn.sendall(response)


def run(env, *args):
    return subprocess.run([*OPENER, *args], env=env, capture_output=True, text=True, timeout=6, check=False)


def test_live(root, env):
    # A normal Ghostty window titled "aerc" is a fallback for manual launches.
    # Editing the helper in another terminal must never steal focus.
    generic = {"id": 5, "app_id": "com.mitchellh.ghostty", "title": "aerc"}
    dedicated = {"id": 9, "app_id": "com.jungbl33.aerc"}
    editor = dict(generic, id=3, title="hx aerc-open-mail.py")
    stub(
        root / "niri",
        """
if [[ "$*" == 'msg --json windows' ]]; then
    echo "$WINDOWS"
else
    echo "$*" >> "$XDG_RUNTIME_DIR/focus"
fi""",
    )
    with listen(root) as server:
        for command, windows, focus in [
            (["--", "_" * 255], [generic, dedicated], 9),
            ([], [editor, generic], 5),
            ([], [editor], None),
        ]:
            with subprocess.Popen(
                [*OPENER, *command], env=dict(env, WINDOWS=json.dumps(windows)), stderr=subprocess.PIPE
            ) as proc:
                reply(server, [*VIEW, command[-1]] if command else [])
                assert proc.wait(timeout=4) == (0 if focus else 1)
        assert (root / "focus").read_text().splitlines() == [
            "msg action focus-window --id 9",
            "msg action focus-window --id 5",
        ]
    assert not (root / "launch").exists()


def test_startup(root, env):
    # Leave a refused socket behind, as happens after a Ghostty hangup.
    with listen(root):
        pass
    with subprocess.Popen([*OPENER, "--", "-p"], env=env) as proc:
        launch = root / "launch"
        deadline = time.monotonic() + 3
        while not launch.exists():
            assert time.monotonic() < deadline and proc.poll() is None, "Ghostty did not start"
            time.sleep(0.01)
        # Hold the socket closed until a zero-budget contender times out, while
        # a concurrent waiter shares the same launch and delivers its own UID.
        contender = run(dict(env, AERC_OPEN_MAIL_WAIT_SECONDS="0"), "M3")
        assert contender.returncode == 1 and "timed out" in contender.stderr, contender
        with subprocess.Popen([*OPENER, "M2"], env=env) as waiter:
            (root / "aerc.sock").unlink()
            with listen(root) as server:
                pending = {(*VIEW, "-p"), (*VIEW, "M2")}
                not_ready_sent = False
                while pending:
                    conn, _ = server.accept()
                    with conn, conn.makefile("rb") as reader:
                        conn.settimeout(2)
                        args = tuple(json.loads(reader.readline())["arguments"])
                        assert args in pending, args
                        if args[-1] == "-p" and not not_ready_sent:
                            not_ready_sent = True
                            conn.sendall(b'{"error":"message store not ready"}\n')
                        else:
                            conn.sendall(b'{"error":""}\n')
                            pending.remove(args)
            assert waiter.wait(timeout=4) == 0
        assert proc.wait(timeout=4) == 0
    launches = launch.read_text().splitlines()
    assert len(launches) == 1, launches
    args = launches[0].split()
    assert "--class=com.jungbl33.aerc" in args and "--gtk-single-instance=false" in args
    assert args[-2:] == ["-e", BASH], args


def test_failures(root, env):
    # Once connected, the command may have run. Never retry or start a new UI
    # on EOF, decoding failures, ambiguous JSON, or an explicit command error.
    with listen(root) as server:
        for response in (b"", b"\xff\n", b"{\n", b"[]\n", b"{}\n", b'{"error":false}\n'):
            with subprocess.Popen([*OPENER, "M1"], env=env, text=True, stderr=subprocess.PIPE) as proc:
                reply(server, [*VIEW, "M1"], response)
                _, error = proc.communicate(timeout=4)
                assert proc.returncode == 1 and error and "Traceback" not in error, (response, error)
                assert not select.select([server], [], [], 0)[0], "retried an ambiguous request"
        with subprocess.Popen(OPENER, env=env, text=True, stderr=subprocess.PIPE) as proc:
            reply(server, [], b'{"error":"broken IPC"}\n')
            _, error = proc.communicate(timeout=4)
            assert proc.returncode == 1 and "broken IPC" in error, error
    if os.geteuid() != 0:
        private = root / "private"
        private.mkdir(mode=0o000)
        try:
            error = run(dict(env, XDG_RUNTIME_DIR=str(private)), "M2")
            assert error.returncode == 1 and "Permission denied" in error.stderr, error
        finally:
            private.chmod(0o700)
    assert not (root / "launch").exists()


def test_validation(root, env):
    for value in ("", "bad id", "x\n", "a.b", "한", "{{.Account}}", "M" * 256):
        assert run(env, "--", value).returncode == 2, value
    for option in ("--folder", "--account"):
        for value in ("{{.Account}}", "-p"):
            assert run(env, f"{option}={value}", "M1").returncode == 2, (option, value)
    for value in ("NaN", "inf", "-1", "x"):
        assert run(dict(env, AERC_OPEN_MAIL_WAIT_SECONDS=value), "M1").returncode == 2, value
    assert not (root / "launch").exists()


def test_aerc(root, env):
    binary = sys.argv[3]
    # A signature MIME part makes aerc fetch the full body before marking it
    # read. Its reply must reach Inbox even while Archive is selected.
    for folder in ("Archive", "Inbox"):
        for part in ("cur", "new", "tmp"):
            (root / "mail" / folder / part).mkdir(parents=True)
    inbox = root / "mail/Inbox/cur"
    (inbox / "-p:2,").write_text(
        "From: test@example.org\nSubject: Inbox probe\nMessage-ID: <test@example.org>\n"
        "Content-Type: application/pgp-signature\n\ndisposable message\n"
    )
    (root / "aerc.conf").write_text(
        "[general]\npgp-provider=internal\n[ui]\nauto-mark-read=true\n"
        "[ui:folder=Archive]\nauto-mark-read=false\n"
    )
    (root / "empty").mkdir()
    (root / "accounts.conf").write_text(
        f"[Fastmail]\nsource=maildir://{root}/mail\nfrom=test@example.org\ndefault=Archive\n"
        f"[Empty]\nsource=maildir://{root}/empty\nfrom=empty@example.org\n"
    )
    (root / "accounts.conf").chmod(0o600)
    (root / "binds.conf").touch()
    sock = root / "aerc.sock"
    pid, master = pty.fork()
    if pid == 0:
        termios.tcsetwinsize(0, (32, 120))
        os.chdir(root)
        os.execve(
            binary,
            [binary, "-C", "aerc.conf", "-A", "accounts.conf", "-B", "binds.conf"],
            dict(
                env,
                HOME=str(root),
                TERM="xterm-256color",
                XDG_CONFIG_HOME=str(root / "config"),
                XDG_CACHE_HOME=str(root / "cache"),
                XDG_DATA_HOME=str(root / "data"),
                XDG_STATE_HOME=str(root / "state"),
                GNUPGHOME=str(root / "gnupg"),
            ),
        )

    output = bytearray()

    def wait_for(condition, reason):
        deadline = time.monotonic() + 5
        while not condition():
            assert time.monotonic() < deadline, (reason, output[-300:])
            if select.select([master], [], [], 0.02)[0]:
                output.extend(os.read(master, 65536))
                if b"\x1b[c" in output:
                    os.write(master, b"\x1b[?62;c")
                    output.clear()

    try:
        wait_for(sock.exists, "aerc did not bind its socket")
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(3)
            client.connect(str(sock))
            client.sendall(b'{"arguments":[]}\n')
            client.shutdown(socket.SHUT_WR)
            # json.load waits for EOF, so a leaked server connection times out.
            with client.makefile("rb") as reader:
                assert json.load(reader) == {"error": ""}
        with subprocess.Popen([*OPENER, "--", "-p"], env=env) as opener:
            wait_for(lambda: opener.poll() is not None, "opener stalled")
            assert opener.returncode == 0
        wait_for((inbox / "-p:2,S").exists, "Inbox UID -p was not opened and marked read")
        unready = run(dict(env, AERC_OPEN_MAIL_WAIT_SECONDS="0"), "--account", "Empty", "M1")
        assert unready.returncode == 1 and "message store not ready" in unready.stderr, unready
        missing = run(env, "--folder", "Missing", "M1")
        assert missing.returncode == 1 and "Missing" in missing.stderr, missing

        # Ghostty hangs up the whole group. A vanished terminal can no longer
        # answer Vaxis queries, so stop servicing the PTY before sending HUP.
        os.killpg(pid, signal.SIGHUP)
        with os.fdopen(os.pidfd_open(pid), "rb", buffering=0) as child:
            assert select.select([child], [], [], 3)[0], "aerc did not exit on SIGHUP"
        _, status = os.waitpid(pid, 0)
        assert os.waitstatus_to_exitcode(status) in (0, -signal.SIGHUP), status
    finally:
        os.close(master)
        try:
            if os.waitpid(pid, os.WNOHANG)[0] == 0:
                os.killpg(pid, signal.SIGKILL)
                os.waitpid(pid, 0)
        except ChildProcessError:
            pass


if __name__ == "__main__":
    tests = [test_live, test_startup, test_failures, test_validation]
    if len(sys.argv) > 3:
        tests.append(test_aerc)
    for test in tests:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stub(root / "ghostty", 'echo "$*" >> "$LAUNCH_LOG"')
            env = dict(
                os.environ,
                PATH=tmp,
                LAUNCH_LOG=str(root / "launch"),
                XDG_RUNTIME_DIR=tmp,
                AERC_OPEN_MAIL_WAIT_SECONDS="3",
                AERC_OPEN_MAIL_GHOSTTY=str(root / "ghostty"),
                AERC_OPEN_MAIL_AERC=BASH,
            )
            test(root, env)
