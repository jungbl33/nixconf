#!/usr/bin/env python3
"""Behavioral contract tests for aerc-open-mail."""

from __future__ import annotations

import json
import os
import pathlib
import shlex
import socket
import subprocess
import sys
import tempfile
import threading

BIN_PATH = sys.argv[1]
RUNTIME_SHELL = sys.argv[2]


def run_cmd(args: list[str], env: dict[str, str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [BIN_PATH, *args],
        env=env,
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )


def write_stub(path: pathlib.Path, body: str) -> pathlib.Path:
    path.write_text(f"#!{RUNTIME_SHELL}\n{body}\n", encoding="utf-8")
    path.chmod(0o755)
    return path


def start_mock_ipc(
    sock_path: pathlib.Path,
    replies: list[dict[str, str] | None],
) -> tuple[list[object], threading.Event, socket.socket, threading.Thread]:
    requests: list[object] = []
    stop_event = threading.Event()
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(str(sock_path))
    srv.listen(8)
    srv.settimeout(0.05)
    reply_idx = 0

    def loop() -> None:
        nonlocal reply_idx
        while not stop_event.is_set():
            try:
                conn, _ = srv.accept()
            except TimeoutError:
                continue
            except OSError:
                break
            with conn:
                raw = conn.makefile("r", encoding="utf-8").readline()
                if not raw:
                    continue
                req = json.loads(raw)
                requests.append(req.get("arguments"))
                if req.get("arguments") == []:
                    resp: dict[str, str] | None = {"error": ""}
                elif reply_idx < len(replies):
                    resp = replies[reply_idx]
                    reply_idx += 1
                else:
                    resp = {"error": ""}
                if resp is not None:
                    conn.sendall((json.dumps(resp) + "\n").encode("utf-8"))

    thread = threading.Thread(target=loop, daemon=True)
    thread.start()
    return requests, stop_event, srv, thread


def stop_mock_ipc(stop_event: threading.Event, srv: socket.socket, thread: threading.Thread) -> None:
    stop_event.set()
    srv.close()
    thread.join(timeout=2)


def main() -> int:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)

        # Case 1: Live socket -> sends :view-uid and focuses existing Niri window without launching Ghostty.
        live_dir = root / "live"
        live_dir.mkdir()
        niri_log = live_dir / "niri.log"
        ghostty_log = live_dir / "ghostty.log"
        niri_stub = write_stub(
            live_dir / "niri",
            f'if [ "$1" = "msg" ] && [ "$2" = "--json" ] && [ "$3" = "windows" ]; then\n'
            f'  printf \'[{{"id": 42, "app_id": "com.jungbl33.aerc", "title": "aerc"}}]\\n\'\n'
            f'  exit 0\n'
            f'fi\n'
            f'printf \'%s\\n\' "$*" >> {shlex.quote(str(niri_log))}\n'
            f'exit 0',
        )
        ghostty_stub = write_stub(
            live_dir / "ghostty",
            f'printf \'%s\\n\' "$*" >> {shlex.quote(str(ghostty_log))}\nexit 0',
        )

        sock1 = live_dir / "aerc.sock"
        reqs1, stop1, srv1, th1 = start_mock_ipc(sock1, [{"error": ""}])
        try:
            env1 = dict(
                os.environ,
                XDG_RUNTIME_DIR=str(live_dir),
                PATH=f"{live_dir}:{os.environ.get('PATH', '')}",
                AERC_OPEN_MAIL_GHOSTTY=str(ghostty_stub),
                AERC_OPEN_MAIL_AERC="/bin/sh",
                AERC_OPEN_MAIL_WAIT_SECONDS="2.0",
            )
            res1 = run_cmd(["M123"], env1)
            assert res1.returncode == 0, res1.stderr
            assert reqs1 == [[":view-uid", "-a", "Fastmail", "-f", "Inbox", "M123"]], reqs1
            assert "action focus-window --id 42" in niri_log.read_text(encoding="utf-8")
            assert not ghostty_log.exists(), "ghostty must not launch when IPC succeeds"

            # Case 1b: No email ID focuses existing instance via ping without calling :view-uid.
            res_ping = run_cmd([], env1)
            assert res_ping.returncode == 0, res_ping.stderr
            assert reqs1[-1] == [], reqs1
        finally:
            stop_mock_ipc(stop1, srv1, th1)

        # Case 2: Cold start -> launches Ghostty with custom class, retries on store readiness.
        cold_dir = root / "cold"
        cold_dir.mkdir()
        sock2 = cold_dir / "aerc.sock"
        cold_ghostty_log = cold_dir / "ghostty.log"
        ghostty_cold = write_stub(
            cold_dir / "ghostty",
            f'printf \'%s\\n\' "$*" >> {shlex.quote(str(cold_ghostty_log))}\nexit 0',
        )

        cancel_delay = threading.Event()
        srv2_holder: list[tuple[list[object], threading.Event, socket.socket, threading.Thread]] = []

        def delayed_server() -> None:
            if cancel_delay.wait(0.2):
                return
            srv2_holder.append(
                start_mock_ipc(
                    sock2,
                    [{"error": "message store not ready"}, {"error": ""}],
                )
            )

        starter = threading.Thread(target=delayed_server, daemon=True)
        starter.start()
        try:
            env2 = dict(
                os.environ,
                XDG_RUNTIME_DIR=str(cold_dir),
                PATH="",
                AERC_OPEN_MAIL_GHOSTTY=str(ghostty_cold),
                AERC_OPEN_MAIL_AERC="/bin/sh",
                AERC_OPEN_MAIL_WAIT_SECONDS="3.0",
            )
            res2 = run_cmd(["M456"], env2)
            assert res2.returncode == 0, res2.stderr
            starter.join(timeout=2)
            r2, _, _, _ = srv2_holder[0]
            assert len(r2) == 2, f"expected 2 attempts (not ready + ok), got {r2}"
            assert r2[0] == [":view-uid", "-a", "Fastmail", "-f", "Inbox", "M456"]
            g_args = cold_ghostty_log.read_text(encoding="utf-8")
            assert "--class=com.jungbl33.aerc" in g_args, g_args
            assert "--gtk-single-instance=false" in g_args, g_args
            assert "--title=aerc" in g_args, g_args
        finally:
            cancel_delay.set()
            starter.join(timeout=2)
            if srv2_holder:
                _, st2, sr2, th2 = srv2_holder[0]
                stop_mock_ipc(st2, sr2, th2)

        # Case 3: Empty IPC reply fails as protocol error without spawning duplicate Ghostty/aerc.
        eof_dir = root / "eof"
        eof_dir.mkdir()
        sock3 = eof_dir / "aerc.sock"
        eof_ghostty_log = eof_dir / "ghostty.log"
        ghostty_eof = write_stub(
            eof_dir / "ghostty",
            f'printf \'%s\\n\' "$*" >> {shlex.quote(str(eof_ghostty_log))}\nexit 0',
        )
        reqs3, stop3, srv3, th3 = start_mock_ipc(sock3, [None])
        try:
            env3 = dict(
                os.environ,
                XDG_RUNTIME_DIR=str(eof_dir),
                PATH="",
                AERC_OPEN_MAIL_GHOSTTY=str(ghostty_eof),
                AERC_OPEN_MAIL_AERC="/bin/sh",
                AERC_OPEN_MAIL_WAIT_SECONDS="2.0",
            )
            res3 = run_cmd(["M789"], env3)
            assert res3.returncode == 1, res3.returncode
            assert "empty IPC response" in res3.stderr, res3.stderr
            assert len(reqs3) == 1, reqs3
            assert not eof_ghostty_log.exists(), "empty IPC reply must not launch a duplicate aerc"
        finally:
            stop_mock_ipc(stop3, srv3, th3)

        # Case 4: Validation rejects whitespace/control chars, bogus flags, and invalid wait seconds with exit 2.
        res_bad_id = run_cmd(["bad id"], env2)
        assert res_bad_id.returncode == 2, res_bad_id.returncode
        res_bad_flag = run_cmd(["--bogus-flag"], env2)
        assert res_bad_flag.returncode == 2, res_bad_flag.returncode
        for bad_wait in ("not-a-number", "-1", "nan", "inf"):
            res_bad_wait = run_cmd(["M1"], dict(env2, AERC_OPEN_MAIL_WAIT_SECONDS=bad_wait))
            assert res_bad_wait.returncode == 2, (bad_wait, res_bad_wait.returncode)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
