"""Open aerc (optionally focusing a specific JMAP email UID) inside Niri."""

from __future__ import annotations

import argparse
import fcntl
import json
import math
import os
import re
import shutil
import socket
import subprocess
import sys
import time
from typing import Literal

APP_CLASS = "com.jungbl33.aerc"
IpcStatus = Literal["ok", "not_ready", "error", "unreachable"]


def default_sock_path() -> str:
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    return os.path.join(runtime_dir, "aerc.sock")


def validate_email_id(email_id: str) -> str:
    # aerc expands templates before parsing the quoted IPC arguments.
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,255}", email_id):
        raise argparse.ArgumentTypeError(f"invalid email ID: {email_id!r}")
    return email_id


def send_ipc(sock_path: str, arguments: list[str]) -> tuple[IpcStatus, str | None]:
    payload = (json.dumps({"arguments": arguments}) + "\n").encode("utf-8")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
        conn.settimeout(2.0)
        try:
            conn.connect(sock_path)
        except (FileNotFoundError, ConnectionRefusedError) as exc:
            return "unreachable", str(exc)
        except OSError as exc:
            return "error", f"IPC connection error: {exc}"
        try:
            conn.sendall(payload)
            with conn.makefile("r", encoding="utf-8") as reader:
                line = reader.readline()
        except (OSError, UnicodeDecodeError) as exc:
            return "error", f"IPC read/write error: {exc}"

    if not line:
        return "error", "empty IPC response"

    try:
        resp = json.loads(line)
    except json.JSONDecodeError as exc:
        return "error", f"invalid IPC JSON response: {exc}"

    if not isinstance(resp, dict):
        return "error", f"unexpected IPC JSON response type: {type(resp).__name__}"

    raw_err = resp.get("error")
    if not isinstance(raw_err, str):
        return "error", f"unexpected IPC error field type: {type(raw_err).__name__}"
    if raw_err == "":
        return "ok", None
    if raw_err == "message store not ready":
        return "not_ready", raw_err
    return "error", raw_err


def find_aerc_window_id(windows: object) -> int | None:
    if not isinstance(windows, list):
        return None

    fallback_id: int | None = None
    for win in windows:
        if not isinstance(win, dict):
            continue
        win_id = win.get("id")
        if not isinstance(win_id, int) or isinstance(win_id, bool):
            continue
        app_id = win.get("app_id")
        if app_id == APP_CLASS:
            return win_id
        title = win.get("title")
        if fallback_id is None and app_id == "com.mitchellh.ghostty" and title == "aerc":
            fallback_id = win_id
    return fallback_id


def focus_aerc_window(niri_bin: str | None) -> bool:
    if not niri_bin:
        return False
    try:
        out = subprocess.check_output(
            [niri_bin, "msg", "--json", "windows"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2.0,
        )
        windows = json.loads(out)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError):
        return False

    win_id = find_aerc_window_id(windows)
    if win_id is None:
        return False

    try:
        res = subprocess.run(
            [niri_bin, "msg", "action", "focus-window", "--id", str(win_id)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2.0,
            check=False,
        )
        return res.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def launch_aerc() -> None:
    ghostty_bin = shutil.which(os.environ.get("AERC_OPEN_MAIL_GHOSTTY") or "ghostty")
    aerc_bin = shutil.which(os.environ.get("AERC_OPEN_MAIL_AERC") or "aerc")
    if not ghostty_bin:
        raise RuntimeError("ghostty executable not found")
    if not aerc_bin:
        raise RuntimeError("aerc executable not found")

    subprocess.Popen(
        [
            ghostty_bin,
            f"--class={APP_CLASS}",
            "--gtk-single-instance=false",
            "--title=aerc",
            "-e",
            aerc_bin,
        ],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def open_mail(arguments: list[str], wait_seconds: float) -> None:
    sock_path = default_sock_path()
    niri = shutil.which("niri")
    status, detail = send_ipc(sock_path, arguments)
    deadline = time.monotonic() + wait_seconds
    cold_start = status == "unreachable"

    def retry(reason: str | None) -> tuple[IpcStatus, str | None]:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError(f"timed out waiting for aerc IPC ({reason})")
        time.sleep(min(0.15, remaining))
        return send_ipc(sock_path, arguments)

    if cold_start:
        if not arguments and focus_aerc_window(niri):
            return
        # Noctalia dispatches each click independently. Only one opener starts
        # Ghostty. The others wait for the same socket and send their own UID.
        with open(sock_path + ".launch", "a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                # The previous launcher may have finished before we took the lock.
                status, detail = send_ipc(sock_path, arguments)
                if status == "unreachable":
                    launch_aerc()
            while status == "unreachable":
                status, detail = retry(detail)

    # A bound socket can precede the initial mailbox listing. Never retry a
    # failed read or an ambiguous reply: the command may already have run.
    while status == "not_ready":
        status, detail = retry(detail)
    if status != "ok":
        raise RuntimeError(detail)
    if not focus_aerc_window(niri) and not arguments and not cold_start:
        raise RuntimeError("could not focus the running aerc window")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="aerc-open-mail",
        description="Focus or launch aerc and optionally open a specific JMAP email UID.",
    )
    parser.add_argument("--account", default="Fastmail", help="aerc account name (default: Fastmail)")
    parser.add_argument(
        "--folder", default="Inbox", help="Mailbox name containing the email (default: Inbox)"
    )
    parser.add_argument(
        "email_id", nargs="?", type=validate_email_id, help="Optional JMAP email ID to open via :view-uid"
    )
    args = parser.parse_args(argv)

    raw_wait = os.environ.get("AERC_OPEN_MAIL_WAIT_SECONDS", "12.0")
    try:
        wait_seconds = float(raw_wait)
    except ValueError:
        parser.error(f"invalid AERC_OPEN_MAIL_WAIT_SECONDS: {raw_wait!r}")
    if not math.isfinite(wait_seconds) or wait_seconds < 0:
        parser.error(f"AERC_OPEN_MAIL_WAIT_SECONDS must be a non-negative finite number: {raw_wait!r}")

    arguments = []
    if args.email_id is not None:
        if any("{{" in arg or arg.startswith("-") for arg in (args.account, args.folder)):
            parser.error("invalid account or folder")
        arguments = [":view-uid", "-a", args.account, "-f", args.folder, "--", args.email_id]

    try:
        open_mail(arguments, wait_seconds)
    except (OSError, RuntimeError) as exc:
        print(f"aerc-open-mail: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
