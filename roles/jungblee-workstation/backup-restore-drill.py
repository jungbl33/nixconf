"""Interactive off-host Restic restore and 1Password credential drill.

Runs cleanly from Nushell or Bash on workstations without requiring shell
environment exports or writing secrets to disk.
"""

from __future__ import annotations

import argparse
import getpass
import json
import os
import re
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

DEFAULT_BUCKET = "jungbl33-backups"
DEFAULT_HEADROOM_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB safety margin
R2_HOST_RE = re.compile(r"^[A-Za-z0-9-]+\.r2\.cloudflarestorage\.com$")
ACCOUNT_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")
BUCKET_RE = re.compile(r"^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$")

REQUIRED_DIRS = (
    "home/jungblee/Documents",
    "home/jungblee/Projects",
    "home/jungblee/.local/share/t3code/workspaces/conversation",
    "home/jungblee/.claude/projects/-home-jungblee--local-state-t3code-orion-projects-bot-bus/memory",
    "home/jungblee/.config/systemd/user",
)
REQUIRED_FILES = ("home/jungblee/.local/state/bot-bus/cases.md",)


def fail(msg: str) -> None:
    print(f"backup-restore-drill: {msg}", file=sys.stderr)
    raise SystemExit(1)


def parse_r2_base(raw: str, fallback_bucket: str | None = None) -> tuple[str, str]:
    """Validate an R2 account ID or full R2 URL and return (endpoint_url, bucket).

    Preserves the bucket from a pasted full URL instead of discarding it, and
    strictly validates scheme, authority, and absence of embedded credentials.
    """
    text = raw.strip()
    text = text.removeprefix("s3:")
    text = text.rstrip("/")
    if not text:
        raise ValueError("empty R2 account ID or URL")

    if "://" in text:
        parsed = urlsplit(text)
        if parsed.scheme != "https":
            raise ValueError(f"R2 URL must use https: {raw}")
        if parsed.username or parsed.password or parsed.port is not None:
            raise ValueError("R2 URL must not include embedded credentials or port")
        if parsed.query or parsed.fragment:
            raise ValueError("R2 URL must not include query or fragment")
        host = (parsed.hostname or "").lower()
        if not R2_HOST_RE.fullmatch(host):
            raise ValueError(f"R2 host must end with .r2.cloudflarestorage.com: {host!r}")
        segments = [seg for seg in parsed.path.split("/") if seg]
        if segments:
            bucket = segments[0]
        elif fallback_bucket:
            bucket = fallback_bucket
        else:
            raise ValueError("R2 URL has no bucket segment and no bucket was provided")
        endpoint = f"https://{host}"
    else:
        if not ACCOUNT_ID_RE.fullmatch(text):
            raise ValueError(f"invalid R2 account ID: {text!r}")
        if not fallback_bucket:
            raise ValueError("bucket is required when passing a bare account ID")
        bucket = fallback_bucket
        endpoint = f"https://{text}.r2.cloudflarestorage.com"

    if not BUCKET_RE.fullmatch(bucket):
        raise ValueError(f"invalid R2 bucket name: {bucket!r}")
    return endpoint, bucket


def r2_repo_url(endpoint: str, bucket: str, suffix: str) -> str:
    return f"s3:{endpoint}/{bucket}/{suffix}"


def prompt_r2_credentials() -> tuple[str, str, dict[str, str]]:
    print("\n[1Password] Cloudflare R2 자격 증명을 입력하세요.", file=sys.stderr)
    raw = input(
        "R2 Endpoint URL 또는 Account ID (예: s3:https://<id>.r2.cloudflarestorage.com/jungbl33-backups/orion): "
    ).strip()
    if not raw:
        fail("R2 Endpoint URL 또는 Account ID가 비어 있습니다.")

    # Try parsing directly first so a pasted full URL preserves its bucket.
    try:
        endpoint, bucket = parse_r2_base(raw, fallback_bucket=None)
    except ValueError as err:
        if "no bucket" in str(err) or "bucket is required" in str(err):
            bucket_in = input(f"R2 Bucket [기본값: {DEFAULT_BUCKET}]: ").strip() or DEFAULT_BUCKET
            try:
                endpoint, bucket = parse_r2_base(raw, fallback_bucket=bucket_in)
            except ValueError as err2:
                fail(str(err2))
        else:
            fail(str(err))

    key_id = input("R2 Access Key ID: ").strip()
    if not key_id:
        fail("R2 Access Key ID가 비어 있습니다.")
    secret_key = getpass.getpass("R2 Secret Access Key: ")
    if not secret_key:
        fail("R2 Secret Access Key가 비어 있습니다.")

    aws_env = {
        "AWS_ACCESS_KEY_ID": key_id,
        "AWS_SECRET_ACCESS_KEY": secret_key,
        "AWS_DEFAULT_REGION": "auto",
    }
    return endpoint, bucket, aws_env


def restic_env(repo: str, password: str, extra: dict[str, str] | None = None) -> dict[str, str]:
    """Build an isolated subprocess environment immune to inherited RESTIC_* overrides."""
    env = {
        "PATH": os.environ.get("PATH", ""),
        "HOME": os.environ.get("HOME", "/tmp"),
        "RESTIC_REPOSITORY": repo,
        "RESTIC_PASSWORD": password,
    }
    if extra:
        env.update(extra)
    return env


def run_restic(
    args: list[str],
    repo: str,
    password: str,
    extra_env: dict[str, str] | None = None,
    *,
    capture: bool = False,
) -> subprocess.CompletedProcess[str]:
    cmd = ["restic", "--no-cache", "--no-lock", *args]
    res = subprocess.run(
        cmd,
        env=restic_env(repo, password, extra_env),
        text=True,
        capture_output=capture,
        check=False,
    )
    if res.returncode != 0:
        detail = (res.stderr or res.stdout or "").strip() if capture else ""
        suffix = f": {detail}" if detail else ""
        fail(f"restic {' '.join(args)} failed (exit {res.returncode}){suffix}")
    return res


def force_rmtree(path: Path) -> None:
    if not path.exists():
        return
    for root, dirs, files in os.walk(path):
        root_p = Path(root)
        try:
            root_p.chmod(root_p.stat().st_mode | stat.S_IRWXU)
        except OSError:
            pass
        for name in dirs:
            p = root_p / name
            if not p.is_symlink():
                try:
                    p.chmod(p.stat().st_mode | stat.S_IRWXU)
                except OSError:
                    pass
        for name in files:
            p = root_p / name
            if not p.is_symlink():
                try:
                    p.chmod(p.stat().st_mode | stat.S_IRUSR | stat.S_IWUSR)
                except OSError:
                    pass
    shutil.rmtree(path)


def ensure_no_symlink_chain(root: Path, rel: str | Path) -> Path:
    """Resolve `root / rel` while rejecting any symlink component along the chain."""
    cur = root
    for part in Path(rel).parts:
        if part in ("", "."):
            continue
        if part == "..":
            fail(f"unsafe relative path component in {rel}")
        cur = cur / part
        if not os.path.lexists(cur):
            fail(f"missing restored path component: /{cur.relative_to(root)}")
        if cur.is_symlink():
            fail(f"refusing symlink in restored path: /{cur.relative_to(root)}")
    return cur


def validate_local_repo_override(raw: str, env_name: str) -> str:
    """Restrict test-only repo overrides to existing absolute local directories."""
    if "://" in raw or raw.startswith(("s3:", "rest:", "sftp:", "rclone:")):
        fail(f"{env_name} must be an absolute local directory path, not a remote URL")
    p = Path(raw)
    if not p.is_absolute() or not p.is_dir():
        fail(f"{env_name} must point to an existing absolute local directory: {raw}")
    return str(p)


def verify_sqlite_db(db_path: Path) -> None:
    if db_path.is_symlink() or not db_path.is_file():
        fail(f"expected regular SQLite file, got: {db_path}")
    if db_path.stat().st_size == 0:
        fail(f"SQLite backup is empty (0 bytes): {db_path.name}")
    try:
        conn = sqlite3.connect(f"{db_path.absolute().as_uri()}?mode=ro", uri=True)
        try:
            rows = conn.execute("PRAGMA integrity_check;").fetchall()
            table_count = conn.execute(
                "SELECT count(*) FROM sqlite_master WHERE type = 'table';"
            ).fetchone()[0]
        finally:
            conn.close()
    except sqlite3.DatabaseError as err:
        fail(f"SQLite error on {db_path.name}: {err}")
    if rows != [("ok",)]:
        fail(f"SQLite integrity_check failed for {db_path.name}: {rows}")
    if table_count < 1:
        fail(f"SQLite backup has no tables: {db_path.name}")
    print(f"  SQLite {db_path.name:<32} ok ({table_count} tables, {db_path.stat().st_size} bytes)")


def verify_orion_restore(repo: str, password: str, extra_env: dict[str, str] | None) -> None:
    print(f"\n=== Orion 백업 복원 및 무결성 검증 ({repo}) ===")
    snap_res = run_restic(["snapshots", "--latest", "5", "--json"], repo, password, extra_env, capture=True)
    snaps: list[dict[str, Any]] = json.loads(snap_res.stdout or "[]")
    if not snaps:
        fail("Orion repository contains no snapshots")
    for s in snaps:
        print(f"  snapshot {s.get('short_id', s.get('id', '?')[:8])}  {s.get('time', '?')}  {s.get('hostname', '?')}")

    target_id = snaps[-1]["id"]
    stats_res = run_restic(
        ["stats", target_id, "--mode", "restore-size", "--json"],
        repo,
        password,
        extra_env,
        capture=True,
    )
    restore_bytes = int(json.loads(stats_res.stdout)["total_size"])
    headroom_bytes = int(os.environ.get("BACKUP_DRILL_HEADROOM_BYTES", str(DEFAULT_HEADROOM_BYTES)))
    tmp_base = Path(os.environ.get("BACKUP_DRILL_TMPDIR", tempfile.gettempdir()))
    avail_bytes = shutil.disk_usage(tmp_base).free
    need_bytes = restore_bytes + headroom_bytes
    if avail_bytes < need_bytes:
        fail(
            f"insufficient free space in {tmp_base}: "
            f"{avail_bytes // (1024 * 1024)} MiB free < "
            f"{need_bytes // (1024 * 1024)} MiB required "
            f"(snapshot {restore_bytes // (1024 * 1024)} MiB + headroom "
            f"{headroom_bytes // (1024 * 1024)} MiB); do not run on Orion's 59 GiB root disk"
        )

    restore_dir = Path(tempfile.mkdtemp(prefix="orion-restore-drill.", dir=tmp_base))
    try:
        restore_dir.chmod(0o700)
        print(f"  Restoring pinned snapshot {target_id[:8]} ({restore_bytes // (1024 * 1024)} MiB)...")
        run_restic(["restore", target_id, "--target", str(restore_dir)], repo, password, extra_env)

        sqlite_dir = ensure_no_symlink_chain(restore_dir, "var/tmp/orion-backup-sqlite")
        if not sqlite_dir.is_dir():
            fail(f"missing SQLite snapshot directory: {sqlite_dir}")
        required_db = ensure_no_symlink_chain(restore_dir, "var/tmp/orion-backup-sqlite/t3-statev2.sqlite")
        if not required_db.is_file():
            fail("required SQLite backup missing: t3-statev2.sqlite")
        dbs = sorted(sqlite_dir.glob("*.sqlite"))
        if not dbs:
            fail(f"no *.sqlite files found in {sqlite_dir}")
        for db in dbs:
            verify_sqlite_db(db)

        for rel in REQUIRED_DIRS:
            p = ensure_no_symlink_chain(restore_dir, rel)
            if not p.is_dir():
                fail(f"missing or invalid restored directory: /{rel}")
            print(f"  Dir    OK  /{rel}")
        for rel in REQUIRED_FILES:
            p = ensure_no_symlink_chain(restore_dir, rel)
            if not p.is_file() or p.stat().st_size == 0:
                fail(f"missing or empty restored file: /{rel}")
            print(f"  File   OK  /{rel}")
    finally:
        force_rmtree(restore_dir)

    print(
        f"[PASS] Orion 스냅샷 {target_id[:8]} 복원, SQLite {len(dbs)}개 무결성, "
        f"핵심 경로 {len(REQUIRED_DIRS) + len(REQUIRED_FILES)}개 확인 및 임시 디렉터리 정리 완료."
    )


def verify_vega_mail_r2(repo: str, password: str, extra_env: dict[str, str] | None) -> None:
    print(f"\n=== Vega 메일 R2 암호 교차 확인 ({repo}) ===")
    snap_res = run_restic(["snapshots", "--latest", "3", "--json"], repo, password, extra_env, capture=True)
    snaps: list[dict[str, Any]] = json.loads(snap_res.stdout or "[]")
    if not snaps:
        fail("Vega mail R2 repository contains no snapshots")
    for s in snaps:
        print(f"  snapshot {s.get('short_id', s.get('id', '?')[:8])}  {s.get('time', '?')}  {s.get('hostname', '?')}")
    print(f"[PASS] Vega 메일 R2 복호화 및 최신 스냅샷 {len(snaps)}건 확인 완료.")


def main(argv: list[str] | None = None) -> int:
    os.umask(0o077)
    signal.signal(signal.SIGTERM, lambda _s, _f: sys.exit(143))

    parser = argparse.ArgumentParser(
        prog="backup-restore-drill",
        description=(
            "Verify Orion R2 restore (SQLite integrity + core paths) and Vega mail R2 "
            "decryption from a workstation using only 1Password-held credentials."
        ),
    )
    group = parser.add_mutually_exclusive_group()
    group.add_argument(
        "--orion",
        action="store_true",
        help="Verify Orion R2 restore and SQLite integrity only",
    )
    group.add_argument(
        "--vega-mail",
        action="store_true",
        help="Verify Vega mail R2 password/decryption (--latest 3) only",
    )
    args = parser.parse_args(argv)

    run_orion = not args.vega_mail
    run_mail = not args.orion

    raw_orion_override = os.environ.get("BACKUP_DRILL_ORION_REPO", "")
    raw_mail_override = os.environ.get("BACKUP_DRILL_MAIL_REPO", "")
    orion_repo = validate_local_repo_override(raw_orion_override, "BACKUP_DRILL_ORION_REPO") if raw_orion_override else ""
    mail_repo = validate_local_repo_override(raw_mail_override, "BACKUP_DRILL_MAIL_REPO") if raw_mail_override else ""
    orion_extra_env: dict[str, str] | None = None
    mail_extra_env: dict[str, str] | None = None

    need_r2_prompt = (run_orion and not orion_repo) or (run_mail and not mail_repo)
    if need_r2_prompt:
        endpoint, bucket, aws_env = prompt_r2_credentials()
        if run_orion and not orion_repo:
            orion_repo = r2_repo_url(endpoint, bucket, "orion")
            orion_extra_env = aws_env
        if run_mail and not mail_repo:
            mail_repo = r2_repo_url(endpoint, bucket, "vega-mail")
            mail_extra_env = aws_env

    orion_pw = ""
    if run_orion:
        orion_pw = os.environ.get("BACKUP_DRILL_ORION_PASSWORD") or getpass.getpass(
            "Orion Restic encryption password (1Password): "
        )
        if not orion_pw:
            fail("Orion Restic password is empty")
        verify_orion_restore(orion_repo, orion_pw, orion_extra_env)

    if run_mail:
        mail_pw = os.environ.get("BACKUP_DRILL_MAIL_PASSWORD") or ""
        if not mail_pw:
            prompt = (
                "Mail Restic encryption password (1Password, Orion과 같으면 Enter): "
                if run_orion
                else "Mail Restic encryption password (1Password): "
            )
            mail_pw = getpass.getpass(prompt)
            if not mail_pw and run_orion:
                mail_pw = orion_pw
        if not mail_pw:
            fail("Mail Restic password is empty")
        verify_vega_mail_r2(mail_repo, mail_pw, mail_extra_env)

    print("\n[ALL PASS] 요청한 복원·복호화 모의 훈련이 모두 통과했습니다.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
