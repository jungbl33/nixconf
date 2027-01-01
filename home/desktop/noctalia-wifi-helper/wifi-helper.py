#!/usr/bin/env python3
"""Safe nmcli bridge for Noctalia Wi-Fi helper (memory-only guest + 802.1X without CA)."""

from __future__ import annotations

import argparse
import getpass
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

TEMP_CON_PREFIX = "noctalia-temp-"


def run_nmcli(argv: list[str], *, timeout: int = 30) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["nmcli", *argv],
        text=True,
        capture_output=True,
        timeout=timeout,
        check=False,
    )


def split_nmcli_terse(line: str, expected_fields: int) -> list[str]:
    """Split a `nmcli -t -e yes` colon-delimited line honoring `\\:` and `\\\\`."""
    fields: list[str] = []
    cur: list[str] = []
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if ch == "\\" and i + 1 < n:
            cur.append(line[i + 1])
            i += 2
            continue
        if ch == ":" and len(fields) < expected_fields - 1:
            fields.append("".join(cur))
            cur = []
            i += 1
            continue
        cur.append(ch)
        i += 1
    fields.append("".join(cur))
    while len(fields) < expected_fields:
        fields.append("")
    return fields


def encode_nm_passwd_value(secret: str) -> str:
    """Escape backslashes and outer spaces/tabs per NetworkManager's passwd-file parser."""
    if not secret:
        return ""
    escaped = secret.replace("\\", "\\\\")
    if secret[0] in (" ", "\t"):
        escaped = "\\" + escaped
    if len(secret) >= 2 and secret[-1] in (" ", "\t"):
        escaped = escaped[:-1] + "\\" + escaped[-1]
    return escaped


def find_wifi_device() -> str | None:
    res = run_nmcli(["-t", "-e", "yes", "-f", "DEVICE,TYPE,STATE", "device", "status"])
    if res.returncode != 0:
        return None
    for line in res.stdout.splitlines():
        if not line:
            continue
        dev, dev_type, _state = split_nmcli_terse(line, 3)
        if dev_type == "wifi" and dev:
            return dev
    return None


def classify_security(security: str) -> str:
    upper = security.upper()
    if "802.1X" in upper or "EAP" in upper:
        return "eap"
    tokens = {tok for tok in upper.replace("/", " ").split() if tok}
    if not tokens or tokens <= {"--", "NONE"} or "OWE-TM" in tokens:
        return "open"
    if tokens <= {"OWE"}:
        return "owe"
    return "wpa"


def active_wifi_connection(device: str) -> tuple[str | None, str | None]:
    res = run_nmcli(["-t", "-e", "yes", "-f", "UUID,NAME,TYPE,DEVICE", "connection", "show", "--active"])
    if res.returncode != 0:
        return None, None
    for line in res.stdout.splitlines():
        if not line:
            continue
        uuid, name, conn_type, dev = split_nmcli_terse(line, 4)
        if conn_type == "802-11-wireless" and dev == device:
            return uuid or None, name or None
    return None, None


def scan_networks(*, rescan: bool) -> dict[str, object]:
    device = find_wifi_device()
    if not device:
        return {"device": None, "networks": [], "error": "No Wi-Fi device found"}

    argv = [
        "-t",
        "-e",
        "yes",
        "-f",
        "IN-USE,SSID,SIGNAL,SECURITY,BARS",
        "device",
        "wifi",
        "list",
        "ifname",
        device,
    ]
    if rescan:
        argv.extend(["--rescan", "yes"])
    try:
        res = run_nmcli(argv, timeout=25)
    except subprocess.TimeoutExpired:
        return {"device": device, "networks": [], "error": "Wi-Fi scan timed out"}
    if res.returncode != 0:
        err = (res.stderr or res.stdout).strip() or f"nmcli exited {res.returncode}"
        return {"device": device, "networks": [], "error": err}

    by_ssid: dict[str, dict[str, object]] = {}
    for line in res.stdout.splitlines():
        if not line:
            continue
        in_use_raw, ssid, sig_raw, sec_raw, bars = split_nmcli_terse(line, 5)
        if not ssid:
            continue
        try:
            signal = int(sig_raw)
        except ValueError:
            signal = 0
        in_use = in_use_raw.strip() == "*"
        security = sec_raw.strip() if sec_raw.strip() and sec_raw.strip() != "--" else "Open"
        entry = {
            "ssid": ssid,
            "in_use": in_use,
            "signal": signal,
            "security": security,
            "mode": classify_security(sec_raw),
            "bars": bars.strip(),
        }
        prev = by_ssid.get(ssid)
        if prev is None or (entry["in_use"] and not prev["in_use"]) or (
            entry["in_use"] == prev["in_use"] and int(entry["signal"]) > int(prev["signal"])
        ):
            by_ssid[ssid] = entry

    networks = sorted(
        by_ssid.values(),
        key=lambda item: (not bool(item["in_use"]), -int(item["signal"]), str(item["ssid"]).lower()),
    )
    return {"device": device, "networks": networks}


def cmd_status() -> int:
    device = find_wifi_device()
    if not device:
        print(json.dumps({"device": None, "connected": False, "ssid": "", "signal": 0, "security": "", "uuid": ""}))
        return 0
    uuid, _name = active_wifi_connection(device)
    scan = scan_networks(rescan=False)
    active_net = next((n for n in scan.get("networks", []) if n.get("in_use")), None)
    if active_net:
        print(
            json.dumps(
                {
                    "device": device,
                    "connected": True,
                    "ssid": active_net["ssid"],
                    "signal": active_net["signal"],
                    "security": active_net["security"],
                    "uuid": uuid or "",
                }
            )
        )
    else:
        print(
            json.dumps(
                {
                    "device": device,
                    "connected": False,
                    "ssid": "",
                    "signal": 0,
                    "security": "",
                    "uuid": uuid or "",
                }
            )
        )
    return 0


def read_and_unlink_secret(secret_file: str | None) -> str:
    if not secret_file:
        return ""
    path = Path(secret_file)
    try:
        if path.is_symlink() or not path.is_file():
            raise ValueError("secret file must be an existing regular file")
        secret = path.read_text(encoding="utf-8")
        if secret.endswith("\r\n"):
            secret = secret[:-2]
        elif secret.endswith("\n"):
            secret = secret[:-1]
        if "\n" in secret or "\r" in secret or "\0" in secret:
            raise ValueError("secret must not contain newline or NUL characters")
        return secret
    finally:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass


def _is_in_memory_filename(filename: str) -> bool:
    stripped = filename.strip()
    return (
        stripped == ""
        or stripped.startswith("/run/NetworkManager/")
        or stripped.startswith("/var/run/NetworkManager/")
    )


def delete_helper_temp_connections(username: str) -> None:
    """Delete only in-memory temporary Wi-Fi profiles created by this helper for `username`.

    Never deletes disk-saved `/etc/NetworkManager/system-connections` profiles,
    even if they are scoped to `user:<username>`.
    """
    res = run_nmcli(["-t", "-e", "yes", "-f", "UUID,NAME,TYPE,FILENAME", "connection", "show"])
    if res.returncode != 0:
        return
    expected_perm = f"user:{username}"
    for line in res.stdout.splitlines():
        if not line:
            continue
        uuid, name, conn_type, filename = split_nmcli_terse(line, 4)
        if conn_type != "802-11-wireless" or not uuid:
            continue
        if not name.startswith(TEMP_CON_PREFIX) or not _is_in_memory_filename(filename):
            continue
        perm_res = run_nmcli(["-e", "no", "-g", "connection.permissions", "connection", "show", "uuid", uuid])
        if perm_res.returncode != 0:
            continue
        perms = [p.strip() for p in perm_res.stdout.strip().split(",") if p.strip()]
        if perms == [expected_perm]:
            run_nmcli(["connection", "delete", "uuid", uuid])


def list_existing_persistent_wifi(con_name: str) -> list[str]:
    """Return existing same-named saved Wi-Fi profile UUIDs (deleted only after new profile activates)."""
    res = run_nmcli(["-t", "-e", "yes", "-f", "UUID,NAME,TYPE,FILENAME", "connection", "show"])
    if res.returncode != 0:
        return []
    uuids: list[str] = []
    for line in res.stdout.splitlines():
        if not line:
            continue
        uuid, name, conn_type, filename = split_nmcli_terse(line, 4)
        if conn_type == "802-11-wireless" and name == con_name and uuid and not _is_in_memory_filename(filename):
            uuids.append(uuid)
    return uuids


def cmd_disconnect(memory_only: bool) -> int:
    device = find_wifi_device()
    if not device:
        print(json.dumps({"ok": False, "error": "No Wi-Fi device found"}))
        return 1
    res = run_nmcli(["device", "disconnect", device])
    if memory_only:
        delete_helper_temp_connections(getpass.getuser())
    if res.returncode != 0:
        err = (res.stderr or res.stdout).strip() or f"nmcli exited {res.returncode}"
        print(json.dumps({"ok": False, "error": err}))
        return 1
    print(json.dumps({"ok": True}))
    return 0


def parse_created_uuid(stdout_text: str) -> str | None:
    for token in stdout_text.replace("(", " ").replace(")", " ").split():
        if token.count("-") == 4 and len(token) == 36:
            return token
    return None


def cmd_connect(args: argparse.Namespace) -> int:
    try:
        secret = read_and_unlink_secret(args.secret_file)
    except ValueError as exc:
        print(json.dumps({"ok": False, "error": str(exc)}))
        return 1

    ssid = args.ssid
    if not ssid or "\n" in ssid or "\r" in ssid or "\0" in ssid:
        print(json.dumps({"ok": False, "error": "Invalid SSID"}))
        return 1
    if args.mode == "wpa" and not secret:
        print(json.dumps({"ok": False, "error": "Passphrase is required for WPA/WPA2/WPA3"}))
        return 1
    if args.mode == "eap":
        if not args.identity:
            print(json.dumps({"ok": False, "error": "Identity is required for 802.1X"}))
            return 1
        if not secret:
            print(json.dumps({"ok": False, "error": "Password is required for 802.1X"}))
            return 1

    device = find_wifi_device()
    if not device:
        print(json.dumps({"ok": False, "error": "No Wi-Fi device found"}))
        return 1

    username = getpass.getuser()
    prior_persistent_uuids: list[str] = []
    if args.memory_only:
        delete_helper_temp_connections(username)
    else:
        prior_persistent_uuids = list_existing_persistent_wifi(ssid)

    con_name = f"{TEMP_CON_PREFIX}{ssid}" if args.memory_only else ssid
    # Keep `autoconnect yes` + `secret-flags 0` even on `save no` profiles so
    # an active guest session reconnects after suspend/signal drops while the
    # entire profile remains strictly in NetworkManager RAM (/run/NetworkManager)
    # and is wiped on logout and reboot.
    add_argv = [
        "connection",
        "add",
        "save",
        "no" if args.memory_only else "yes",
        "type",
        "wifi",
        "ifname",
        device,
        "con-name",
        con_name,
        "ssid",
        ssid,
        "connection.autoconnect",
        "yes",
    ]
    if args.memory_only:
        add_argv.extend(["connection.permissions", f"user:{username}"])

    secret_key = ""
    if args.mode == "owe":
        add_argv.extend(["wifi-sec.key-mgmt", "owe"])
    elif args.mode == "wpa":
        add_argv.extend(
            [
                "wifi-sec.key-mgmt",
                "wpa-psk",
                "wifi-sec.psk-flags",
                "0",
            ]
        )
        secret_key = "802-11-wireless-security.psk"
    elif args.mode == "eap":
        add_argv.extend(
            [
                "wifi-sec.key-mgmt",
                "wpa-eap",
                "802-1x.eap",
                args.eap,
                "802-1x.phase2-auth",
                args.phase2,
                "802-1x.identity",
                args.identity,
                "802-1x.password-flags",
                "0",
                # Explicitly declare `yes` when not skipping CA verification,
                # because NetworkManager defaults system-ca-certs to false.
                "802-1x.system-ca-certs",
                "no" if args.skip_ca_cert else "yes",
            ]
        )
        if args.anon_identity:
            add_argv.extend(["802-1x.anonymous-identity", args.anon_identity])
        if (not args.skip_ca_cert) and args.domain_suffix_match:
            add_argv.extend(["802-1x.domain-suffix-match", args.domain_suffix_match])
        secret_key = "802-1x.password"

    try:
        add_res = run_nmcli(add_argv, timeout=15)
    except subprocess.TimeoutExpired:
        print(json.dumps({"ok": False, "error": "Timed out creating Wi-Fi profile"}))
        return 1
    if add_res.returncode != 0:
        err = (add_res.stderr or add_res.stdout).strip() or f"nmcli add exited {add_res.returncode}"
        print(json.dumps({"ok": False, "error": err}))
        return 1

    uuid = parse_created_uuid(add_res.stdout)
    target_ref = ["uuid", uuid] if uuid else ["id", con_name]

    pw_path: Path | None = None
    timed_out = False
    up_res: subprocess.CompletedProcess[str] | None = None
    try:
        up_argv = ["--wait", "25", "connection", "up", *target_ref]
        if secret_key:
            runtime_dir = os.environ.get("XDG_RUNTIME_DIR")
            tmp_dir = runtime_dir if runtime_dir and Path(runtime_dir).is_dir() else None
            fd, raw_path = tempfile.mkstemp(prefix="nm-wifi-pw-", dir=tmp_dir)
            pw_path = Path(raw_path)
            try:
                os.fchmod(fd, 0o600)
                with os.fdopen(fd, "w", encoding="utf-8") as fh:
                    fh.write(f"{secret_key}:{encode_nm_passwd_value(secret)}\n")
            except BaseException:
                pw_path.unlink(missing_ok=True)
                raise
            up_argv.extend(["passwd-file", str(pw_path)])

        up_res = run_nmcli(up_argv, timeout=30)
    except subprocess.TimeoutExpired:
        timed_out = True
    finally:
        if pw_path is not None:
            pw_path.unlink(missing_ok=True)

    if timed_out or up_res is None or up_res.returncode != 0:
        try:
            run_nmcli(["connection", "delete", *target_ref], timeout=10)
        except subprocess.TimeoutExpired:
            pass
        if timed_out:
            err = "Timed out activating Wi-Fi connection"
        else:
            err = (up_res.stderr or up_res.stdout).strip() if up_res else "nmcli up failed"
            if not err and up_res is not None:
                err = f"nmcli up exited {up_res.returncode}"
        print(json.dumps({"ok": False, "error": err}))
        return 1

    for old_uuid in prior_persistent_uuids:
        if old_uuid != uuid:
            try:
                run_nmcli(["connection", "delete", "uuid", old_uuid], timeout=10)
            except subprocess.TimeoutExpired:
                pass

    print(json.dumps({"ok": True, "uuid": uuid or "", "ssid": ssid, "memory_only": bool(args.memory_only)}))
    return 0


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Safe nmcli bridge for Noctalia Wi-Fi helper.")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("status")

    p_scan = sub.add_parser("scan")
    p_scan.add_argument("--rescan", action="store_true")

    p_disc = sub.add_parser("disconnect")
    p_disc.add_argument("--memory-only", action="store_true")

    p_conn = sub.add_parser("connect")
    p_conn.add_argument("--ssid", required=True)
    p_conn.add_argument("--mode", choices=["open", "owe", "wpa", "eap"], required=True)
    p_conn.add_argument("--memory-only", action="store_true")
    p_conn.add_argument("--eap", choices=["peap", "ttls"], default="peap")
    p_conn.add_argument("--phase2", choices=["mschapv2", "pap"], default="mschapv2")
    p_conn.add_argument("--identity", default="")
    p_conn.add_argument("--anon-identity", default="")
    p_conn.add_argument("--domain-suffix-match", default="")
    p_conn.add_argument("--skip-ca-cert", action="store_true")
    p_conn.add_argument("--secret-file", default="")

    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    if args.command == "status":
        return cmd_status()
    if args.command == "scan":
        data = scan_networks(rescan=args.rescan)
        print(json.dumps(data))
        return 0 if "error" not in data else 1
    if args.command == "disconnect":
        return cmd_disconnect(args.memory_only)
    if args.command == "connect":
        return cmd_connect(args)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
