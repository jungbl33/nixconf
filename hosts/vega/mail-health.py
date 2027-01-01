#!/usr/bin/env python3
"""Collect non-sensitive Vega mail backup, R2 copy, ACME, and disk health status."""

from __future__ import annotations

import argparse
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

VALID_MARKERS = ("mail-backup", "mail-r2-copy", "mail-maintenance", "mail-r2-restore-drill")

DRILL_SUMMARY_KEYS = (
    "blob_count",
    "email_count_sampled",
    "mailbox_count",
    "snapshot_id",
    "snapshot_time",
    "verified_at",
    "verified_blob_bytes",
)

DRILL_ATTEMPT_KEYS = (
    "attempted_at",
    "cleanup_ok",
    "error_code",
    "snapshot_id",
    "stage",
    "status",
)

SERVICE_PROPS = (
    "LoadState",
    "ActiveState",
    "SubState",
    "Result",
    "ConditionResult",
    "ExecMainStatus",
    "ExecMainExitTimestamp",
)

TIMER_PROPS = (
    "LoadState",
    "ActiveState",
    "LastTriggerUSec",
    "NextElapseUSecRealtime",
)


def utc_now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def atomic_write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, path)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise


def systemctl_show(unit: str, props: tuple[str, ...]) -> dict[str, str]:
    cmd = ["systemctl", "show", "--no-pager"]
    for prop in props:
        cmd.extend(["--property", prop])
    cmd.append(unit)
    res = subprocess.run(cmd, text=True, capture_output=True, check=False, timeout=15)
    out: dict[str, str] = {}
    if res.returncode != 0:
        out["error"] = (res.stderr or f"exit {res.returncode}").strip()
        return out
    for line in res.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k] = v
    return out


def parse_service(unit: str) -> dict[str, object]:
    raw = systemctl_show(unit, SERVICE_PROPS)
    if "error" in raw:
        return {"error": raw["error"]}
    load_state = raw.get("LoadState", "")
    if load_state == "not-found":
        return {"load_state": load_state, "error": f"unit {unit} not found"}
    status_str = raw.get("ExecMainStatus", "")
    try:
        exec_status: int | None = int(status_str) if status_str != "" else None
    except ValueError:
        exec_status = None
    return {
        "load_state": load_state,
        "active_state": raw.get("ActiveState", ""),
        "sub_state": raw.get("SubState", ""),
        "result": raw.get("Result", ""),
        "condition_result": raw.get("ConditionResult", ""),
        "exec_main_status": exec_status,
        "exec_main_exit_timestamp": raw.get("ExecMainExitTimestamp", "") or None,
    }


def parse_timer(unit: str) -> dict[str, object]:
    raw = systemctl_show(unit, TIMER_PROPS)
    if "error" in raw:
        return {"error": raw["error"]}
    load_state = raw.get("LoadState", "")
    if load_state == "not-found":
        return {"load_state": load_state, "error": f"unit {unit} not found"}
    return {
        "load_state": load_state,
        "active_state": raw.get("ActiveState", ""),
        "last_trigger_usec": raw.get("LastTriggerUSec", "") or None,
        "next_elapse_usec": raw.get("NextElapseUSecRealtime", "") or None,
    }


def read_marker(path: Path) -> str | None:
    try:
        text = path.read_text(encoding="utf-8").strip()
    except OSError:
        return None
    return text or None


def read_whitelisted_json(path: Path, allowed_keys: tuple[str, ...]) -> dict[str, object] | None:
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(raw, dict):
        return None
    summary = {k: raw[k] for k in allowed_keys if k in raw}
    return summary or None


def inspect_local_repo(repo_dir: Path) -> dict[str, object]:
    snapshots_dir = repo_dir / "snapshots"
    if not snapshots_dir.is_dir():
        return {"snapshot_count": 0, "latest_snapshot_at": None}
    count = 0
    latest_mtime: float | None = None
    try:
        with os.scandir(snapshots_dir) as entries:
            for entry in entries:
                if not entry.is_file():
                    continue
                count += 1
                mtime = entry.stat().st_mtime
                if latest_mtime is None or mtime > latest_mtime:
                    latest_mtime = mtime
    except OSError:
        return {"snapshot_count": 0, "latest_snapshot_at": None}
    latest_iso = (
        datetime.datetime.fromtimestamp(latest_mtime, tz=datetime.timezone.utc).strftime(
            "%Y-%m-%dT%H:%M:%SZ"
        )
        if latest_mtime is not None
        else None
    )
    return {"snapshot_count": count, "latest_snapshot_at": latest_iso}


def inspect_disk(path: str) -> dict[str, object]:
    try:
        st = os.statvfs(path)
    except OSError as exc:
        return {"error": str(exc)}
    total = st.f_blocks * st.f_frsize
    avail = st.f_bavail * st.f_frsize
    used_pct = round(((total - avail) / total) * 100.0, 1) if total > 0 else 0.0
    return {
        "total_bytes": total,
        "avail_bytes": avail,
        "used_pct": used_pct,
    }


def collect(
    state_dir: Path,
    mail_domain: str,
    repo_dir: Path,
    r2_secrets_dir: Path,
    disk_paths: list[str],
    acme_renew_unit: str | None = None,
) -> dict[str, object]:
    renew_unit = acme_renew_unit or f"acme-order-renew-{mail_domain}.service"
    service_units = (
        "restic-backups-vega-mail.service",
        "restic-copy-vega-mail-to-r2.service",
        "restic-backups-vega-mail-maintenance.service",
        "vega-mail-r2-restore-drill-fetch.service",
        "vega-mail-r2-restore-drill-verify.service",
        renew_unit,
        "stalwart.service",
        "bulwark.service",
        "caddy.service",
    )
    timer_units = (
        "restic-backups-vega-mail.timer",
        "restic-copy-vega-mail-to-r2.timer",
        "restic-backups-vega-mail-maintenance.timer",
        "vega-mail-r2-restore-drill.timer",
        f"acme-renew-{mail_domain}.timer",
    )
    r2_configured = all(
        (r2_secrets_dir / name).is_file()
        for name in ("r2-mail-repository", "r2-mail-password", "r2-env")
    )
    return {
        "schema_version": 1,
        "generated_at": utc_now_iso(),
        "host": "vega",
        "mail_domain": mail_domain,
        "units": {unit: parse_service(unit) for unit in service_units},
        "timers": {unit: parse_timer(unit) for unit in timer_units},
        "markers": {
            "mail_backup_last_success": read_marker(state_dir / "mail-backup.last-success"),
            "mail_r2_copy_last_success": read_marker(state_dir / "mail-r2-copy.last-success"),
            "mail_maintenance_last_success": read_marker(
                state_dir / "mail-maintenance.last-success"
            ),
            "mail_r2_restore_drill_last_success": read_marker(
                state_dir / "mail-r2-restore-drill.last-success"
            ),
        },
        "local_mail_repo": inspect_local_repo(repo_dir),
        "r2_configured": r2_configured,
        "r2_restore_drill": read_whitelisted_json(
            state_dir / "mail-r2-restore-drill.json", DRILL_SUMMARY_KEYS
        ),
        "r2_restore_drill_last_attempt": read_whitelisted_json(
            state_dir / "mail-r2-restore-drill-last-attempt.json", DRILL_ATTEMPT_KEYS
        ),
        "disks": {p: inspect_disk(p) for p in disk_paths},
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", default="/var/lib/vega-health")
    parser.add_argument("--mail-domain", default="mx.jungbl33.com")
    parser.add_argument(
        "--acme-renew-unit",
        help="Exact systemd service unit started by the ACME renewal timer.",
    )
    parser.add_argument("--repo-dir", default="/srv/restic/vega-mail")
    parser.add_argument("--r2-secrets-dir", default="/var/lib/vega-restic-secrets")
    parser.add_argument("--disk-path", action="append", dest="disk_paths")
    parser.add_argument(
        "--mark-success",
        choices=VALID_MARKERS,
        help="Record a UTC ISO-8601 success timestamp marker and exit.",
    )
    args = parser.parse_args(argv)
    state_dir = Path(args.state_dir)

    if args.mark_success:
        atomic_write(state_dir / f"{args.mark_success}.last-success", utc_now_iso() + "\n")
        return 0

    disk_paths = args.disk_paths or ["/", "/srv"]
    payload = collect(
        state_dir=state_dir,
        mail_domain=args.mail_domain,
        repo_dir=Path(args.repo_dir),
        r2_secrets_dir=Path(args.r2_secrets_dir),
        disk_paths=disk_paths,
        acme_renew_unit=args.acme_renew_unit,
    )
    atomic_write(state_dir / "health.json", json.dumps(payload, indent=2, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
