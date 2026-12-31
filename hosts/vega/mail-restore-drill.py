#!/usr/bin/env python3
"""Isolated Cloudflare R2 mail restore drill for Vega (fetch + air-gapped JMAP verify)."""

from __future__ import annotations

import argparse
import base64
import datetime
import email.parser
import grp
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

DRILL_READONLY_PERMISSIONS = (
    "authenticate",
    "jmapMailboxGet",
    "jmapMailboxQuery",
    "jmapEmailGet",
    "jmapEmailQuery",
)

DEFAULT_R2_MAIL_REPO_REGEX = (
    r"^s3:https://[a-z0-9-]+\.r2\.cloudflarestorage\.com/[^/\s]+/vega-mail/?$"
)


class DrillError(RuntimeError):
    """Structured, non-sensitive operational failure for journald and health state."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(f"{code}: {message}")
        self.code = code


def utc_now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def atomic_write(path: Path, content: str, mode: int = 0o644) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp_path, mode)
        os.replace(tmp_path, path)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise


def record_attempt(
    health_dir: Path | None,
    *,
    stage: str,
    status: str,
    cleanup_ok: bool,
    snapshot_id: str | None = None,
    error_code: str | None = None,
) -> None:
    if health_dir is None:
        return
    payload = {
        "attempted_at": utc_now_iso(),
        "cleanup_ok": cleanup_ok,
        "error_code": error_code,
        "snapshot_id": snapshot_id,
        "stage": stage,
        "status": status,
    }
    atomic_write(
        health_dir / "mail-r2-restore-drill-last-attempt.json",
        json.dumps(payload, indent=2, sort_keys=True) + "\n",
        mode=0o644,
    )


def cleanup_work_artifacts(work_dir: Path) -> bool:
    """Remove all restored plaintext artifacts under work_dir; return True only when fully gone."""
    restore_dir = work_dir / "restore"
    stalwart_cfg = work_dir / "stalwart.json"
    snapshot_meta = work_dir / "snapshot.json"

    for p in (stalwart_cfg, snapshot_meta):
        try:
            p.unlink(missing_ok=True)
        except OSError:
            pass

    if restore_dir.exists():
        # Ensure owner-writable directories before removal in case a test or step tightened modes.
        for dirpath, _, _ in os.walk(restore_dir):
            try:
                os.chmod(dirpath, 0o750)
            except OSError:
                pass
        shutil.rmtree(restore_dir, ignore_errors=True)

    return not (restore_dir.exists() or stalwart_cfg.exists() or snapshot_meta.exists())


def assert_masked_paths(paths: list[str]) -> None:
    for raw in paths:
        p = Path(raw)
        if not p.exists():
            continue
        if not p.is_dir():
            raise DrillError("sandbox_masked_path_not_dir", f"masked path {raw} is not a directory")
        try:
            entries = os.listdir(p)
        except PermissionError:
            continue
        if entries:
            raise DrillError(
                "sandbox_masked_path_nonempty",
                f"masked path {raw} is non-empty ({len(entries)} entries)",
            )


def count_files(root: Path) -> int:
    return sum(1 for p in root.rglob("*") if p.is_file())


def chown_tree(root: Path, uid: int, gid: int) -> None:
    os.chown(root, uid, gid)
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames:
            os.chown(os.path.join(dirpath, name), uid, gid)
        for name in filenames:
            os.chown(os.path.join(dirpath, name), uid, gid)


def install_termination_handler() -> None:
    def _on_signal(signum: int, _frame: object) -> None:
        raise DrillError(f"signal_{signum}", f"interrupted by signal {signum}")

    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)


def cmd_fetch(args: argparse.Namespace) -> int:
    install_termination_handler()
    work_dir = Path(args.work_dir)
    health_dir = Path(args.health_dir) if args.health_dir else None
    repo_file = Path(args.repo_file)
    password_file = Path(args.password_file)
    short_id: str | None = None

    try:
        repo_url = repo_file.read_text(encoding="utf-8").strip()
        if not re.match(args.repo_url_regex, repo_url):
            raise DrillError(
                "invalid_repo_url",
                "repository URL does not match the allowed R2 mail endpoint pattern",
            )

        assert_masked_paths(args.masked_paths or [])

        work_dir.mkdir(parents=True, exist_ok=True)
        if not cleanup_work_artifacts(work_dir):
            raise DrillError("pre_fetch_cleanup_failed", "could not remove stale drill artifacts")

        base_restic = [
            "restic",
            "--no-cache",
            "--no-lock",
            "--repository-file",
            str(repo_file),
            "--password-file",
            str(password_file),
        ]

        snap_res = subprocess.run(
            [*base_restic, "snapshots", "--json"],
            text=True,
            capture_output=True,
            check=False,
            timeout=90,
        )
        if snap_res.returncode != 0:
            raise DrillError("restic_snapshots_failed", f"restic snapshots exited {snap_res.returncode}")

        snapshots = json.loads(snap_res.stdout)
        if not isinstance(snapshots, list) or not snapshots:
            raise DrillError("no_r2_snapshots", "no snapshots found in R2 mail repository")

        # Select the single newest snapshot across all host/path groups by timestamp and
        # pin its full 64-char ID for both stats and restore.
        snapshots.sort(key=lambda item: str(item.get("time", "")))
        latest = snapshots[-1]
        full_id = str(latest.get("id", ""))
        short_id = str(latest.get("short_id") or full_id[:8])
        snap_time = str(latest.get("time", ""))
        if len(full_id) < 16 or not short_id or not snap_time:
            raise DrillError("invalid_snapshot_metadata", "snapshot missing id or timestamp")

        stats_res = subprocess.run(
            [*base_restic, "stats", full_id, "--mode", "restore-size", "--json"],
            text=True,
            capture_output=True,
            check=False,
            timeout=120,
        )
        if stats_res.returncode != 0:
            raise DrillError("restic_stats_failed", f"restic stats exited {stats_res.returncode}")
        stats_data = json.loads(stats_res.stdout)
        restore_bytes = int(stats_data.get("total_size", -1))
        if restore_bytes <= 0:
            raise DrillError("invalid_restore_size", f"unexpected restore size {restore_bytes}")
        if restore_bytes > args.max_restore_bytes:
            raise DrillError(
                "restore_exceeds_budget",
                f"snapshot restore size {restore_bytes} exceeds cap {args.max_restore_bytes}",
            )

        free_bytes = shutil.disk_usage(work_dir).free
        needed_bytes = int(restore_bytes * 1.2) + args.min_free_bytes
        if free_bytes < needed_bytes:
            raise DrillError(
                "insufficient_disk_headroom",
                f"free bytes {free_bytes} below required {needed_bytes} (restore={restore_bytes})",
            )

        restore_dir = work_dir / "restore"
        restore_dir.mkdir(parents=True, exist_ok=True)
        rest_res = subprocess.run(
            [*base_restic, "restore", full_id, "--target", str(restore_dir)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
            timeout=420,
        )
        if rest_res.returncode != 0:
            raise DrillError("restic_restore_failed", f"restic restore exited {rest_res.returncode}")

        restored_db = restore_dir / "var/lib/stalwart/db"
        restored_blobs = restore_dir / "srv/stalwart/blobs"
        if not (restored_db / "CURRENT").is_file():
            raise DrillError("missing_restored_db", "restored RocksDB CURRENT missing")
        if not restored_blobs.is_dir():
            raise DrillError("missing_restored_blobs", "restored BlobStore directory missing")

        blob_count = count_files(restored_blobs)
        db_file_count = count_files(restored_db)
        if blob_count <= 0:
            raise DrillError("empty_restored_blobs", "restored BlobStore contains 0 files")

        if args.owner and os.geteuid() == 0:
            user_name, group_name = args.owner.split(":", 1)
            uid = pwd.getpwnam(user_name).pw_uid
            gid = grp.getgrnam(group_name).gr_gid
            chown_tree(restored_db, uid, gid)
            chown_tree(restored_blobs, uid, gid)
            for parent in (
                work_dir,
                restore_dir,
                restore_dir / "var",
                restore_dir / "var/lib",
                restore_dir / "var/lib/stalwart",
                restore_dir / "srv",
                restore_dir / "srv/stalwart",
            ):
                os.chmod(parent, 0o755)

        atomic_write(
            work_dir / "stalwart.json",
            json.dumps({"@type": "RocksDb", "path": str(restored_db)}, indent=2) + "\n",
            mode=0o644,
        )
        atomic_write(
            work_dir / "snapshot.json",
            json.dumps(
                {
                    "blob_count": blob_count,
                    "db_file_count": db_file_count,
                    "full_id": full_id,
                    "restore_bytes": restore_bytes,
                    "short_id": short_id,
                    "time": snap_time,
                },
                indent=2,
                sort_keys=True,
            )
            + "\n",
            mode=0o644,
        )

        print(
            f"fetched R2 mail snapshot {short_id} ({snap_time}): "
            f"blobs={blob_count}, db_files={db_file_count}, bytes={restore_bytes}",
            flush=True,
        )
        return 0
    except BaseException as exc:
        cleaned = cleanup_work_artifacts(work_dir)
        err_code = exc.code if isinstance(exc, DrillError) else type(exc).__name__
        record_attempt(
            health_dir,
            stage="fetch",
            status="failed",
            cleanup_ok=cleaned,
            snapshot_id=short_id,
            error_code=err_code,
        )
        if isinstance(exc, DrillError):
            print(f"mail-restore-drill fetch failed: {exc} (cleanup_ok={cleaned})", file=sys.stderr)
            return 1
        raise


def wait_stalwart_ready(
    proc: subprocess.Popen[bytes], base_url: str, label: str, timeout: float = 45.0
) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise DrillError(
                f"stalwart_{label}_exited",
                f"stalwart ({label}) exited early with rc={proc.returncode}",
            )
        try:
            with urllib.request.urlopen(f"{base_url}/healthz/live", timeout=1.0) as resp:
                if resp.status == 200:
                    return
        except Exception:
            time.sleep(0.25)
    raise DrillError(f"stalwart_{label}_timeout", f"stalwart ({label}) timed out on /healthz/live")


def stop_stalwart(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=15)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


def spawn_stalwart(
    stalwart_bin: str,
    stalwart_cfg: Path,
    public_url: str,
    admin_pw: str,
    port: int,
    recovery: bool,
    stalwart_user: str | None,
) -> subprocess.Popen[bytes]:
    env = {
        "PATH": os.environ.get("PATH", ""),
        "STALWART_PUBLIC_URL": public_url,
        "STALWART_RECOVERY_ADMIN": f"admin:{admin_pw}",
    }
    if "SSL_CERT_FILE" in os.environ:
        env["SSL_CERT_FILE"] = os.environ["SSL_CERT_FILE"]
    if recovery:
        env.update(
            {
                "STALWART_RECOVERY_MODE": "true",
                "STALWART_RECOVERY_MODE_BIND": "127.0.0.1",
                "STALWART_RECOVERY_MODE_PORT": str(port),
            }
        )
    cmd = [stalwart_bin, f"--config={stalwart_cfg}"]
    if stalwart_user and os.geteuid() == 0:
        cmd = [
            "setpriv",
            f"--reuid={stalwart_user}",
            f"--regid={stalwart_user}",
            "--clear-groups",
            "--pdeathsig=TERM",
            *cmd,
        ]
    # Discard stdout/stderr so an undrained pipe can never stall Stalwart or
    # copy restored mail metadata into journald.
    return subprocess.Popen(
        cmd,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def jmap_post(
    url: str, auth_header: str, using: list[str], calls: list[list[object]]
) -> list[list[object]]:
    body = json.dumps({"using": using, "methodCalls": calls}).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        headers={
            "Authorization": auth_header,
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.load(resp)
    responses = data.get("methodResponses")
    if not isinstance(responses, list) or len(responses) != len(calls):
        raise DrillError("jmap_invalid_response", "unexpected JMAP response shape")
    for method_name, payload, call_id in responses:
        if method_name == "error":
            err_type = payload.get("type", "unknown") if isinstance(payload, dict) else "unknown"
            raise DrillError("jmap_method_error", f"JMAP call {call_id} failed ({err_type})")
    return responses


def basic_auth_header(username: str, password: str) -> str:
    raw = base64.b64encode(f"{username}:{password}".encode("utf-8")).decode("ascii")
    return f"Basic {raw}"


def sanitize_and_issue_drill_key(
    base_url: str,
    admin_pw: str,
    target_email: str,
    expected_blobs_dir: str,
    listen_port: int,
) -> tuple[str, dict[str, int]]:
    auth = basic_auth_header("admin", admin_pw)
    mgmt_using = ["urn:ietf:params:jmap:core", "urn:stalwart:jmap"]
    jmap_url = f"{base_url}/jmap"

    res = jmap_post(
        jmap_url,
        auth,
        mgmt_using,
        [
            ["x:MtaRoute/query", {"accountId": "sys"}, "q_routes"],
            ["x:Certificate/query", {"accountId": "sys"}, "q_certs"],
            ["x:AcmeProvider/query", {"accountId": "sys"}, "q_acme"],
            ["x:NetworkListener/query", {"accountId": "sys"}, "q_listeners"],
            [
                "x:NetworkListener/get",
                {
                    "accountId": "sys",
                    "#ids": {
                        "resultOf": "q_listeners",
                        "name": "x:NetworkListener/query",
                        "path": "/ids",
                    },
                },
                "g_listeners",
            ],
            ["x:BlobStore/get", {"accountId": "sys", "ids": ["singleton"]}, "g_blobstore"],
            ["x:Account/query", {"accountId": "sys"}, "q_accounts"],
            [
                "x:Account/get",
                {
                    "accountId": "sys",
                    "#ids": {
                        "resultOf": "q_accounts",
                        "name": "x:Account/query",
                        "path": "/ids",
                    },
                },
                "g_accounts",
            ],
        ],
    )
    by_id = {call_id: payload for _, payload, call_id in res}

    route_ids = list(by_id["q_routes"].get("ids") or [])
    cert_ids = list(by_id["q_certs"].get("ids") or [])
    acme_ids = list(by_id["q_acme"].get("ids") or [])
    listeners = list(by_id["g_listeners"].get("list") or [])
    non_http_listener_ids = [
        l["id"] for l in listeners if "id" in l and l.get("protocol") != "http"
    ]
    http_listeners = [l for l in listeners if l.get("protocol") == "http"]

    blob_stores = list(by_id["g_blobstore"].get("list") or [])
    if not blob_stores or blob_stores[0].get("path") != expected_blobs_dir:
        raise DrillError(
            "unexpected_blobstore_path",
            "restored BlobStore path does not match isolated mount path",
        )

    accounts = list(by_id["g_accounts"].get("list") or [])
    account_id: str | None = None
    for acct in accounts:
        if acct.get("emailAddress") == target_email:
            account_id = str(acct["id"])
            break
    if account_id is None:
        raise DrillError("target_account_missing", f"target account not found (count={len(accounts)})")

    mutations: list[list[object]] = []
    if route_ids:
        mutations.append(["x:MtaRoute/set", {"accountId": "sys", "destroy": route_ids}, "d_routes"])
    if cert_ids:
        mutations.append(["x:Certificate/set", {"accountId": "sys", "destroy": cert_ids}, "d_certs"])
    if acme_ids:
        mutations.append(["x:AcmeProvider/set", {"accountId": "sys", "destroy": acme_ids}, "d_acme"])
    if non_http_listener_ids:
        mutations.append(
            [
                "x:NetworkListener/set",
                {"accountId": "sys", "destroy": non_http_listener_ids},
                "d_listeners",
            ]
        )
    if http_listeners:
        http_id = http_listeners[0]["id"]
        mutations.append(
            [
                "x:NetworkListener/set",
                {
                    "accountId": "sys",
                    "update": {
                        http_id: {
                            "bind": {f"127.0.0.1:{listen_port}": True},
                            "implicitTls": False,
                        }
                    },
                },
                "u_http",
            ]
        )
    else:
        mutations.append(
            [
                "x:NetworkListener/set",
                {
                    "accountId": "sys",
                    "create": {
                        "http": {
                            "name": "http",
                            "protocol": "http",
                            "bind": {f"127.0.0.1:{listen_port}": True},
                            "implicitTls": False,
                        }
                    },
                },
                "c_http",
            ]
        )

    mutations.append(
        [
            "x:ApiKey/set",
            {
                "accountId": account_id,
                "create": {
                    "drill": {
                        "description": "ephemeral R2 restore drill read-only verification",
                        "permissions": {
                            "@type": "Replace",
                            "permissions": {p: True for p in DRILL_READONLY_PERMISSIONS},
                        },
                        "allowedIps": {},
                    }
                },
            },
            "c_key",
        ]
    )

    mut_res = jmap_post(jmap_url, auth, mgmt_using, mutations)
    mut_by_id = {call_id: payload for _, payload, call_id in mut_res}
    for cid, payload in mut_by_id.items():
        if payload.get("notDestroyed") or payload.get("notCreated") or payload.get("notUpdated"):
            raise DrillError("sanitization_mutation_failed", f"mutation {cid} rejected by Stalwart")

    created_key = (mut_by_id["c_key"].get("created") or {}).get("drill") or {}
    secret = created_key.get("secret")
    if not isinstance(secret, str) or not secret:
        raise DrillError("missing_drill_apikey", "Stalwart did not return an ephemeral ApiKey")

    return secret, {
        "removed_acme": len(acme_ids),
        "removed_certs": len(cert_ids),
        "removed_listeners": len(non_http_listener_ids),
        "removed_routes": len(route_ids),
    }


def verify_jmap_read(base_url: str, api_token: str) -> tuple[int, int, int]:
    auth = f"Bearer {api_token}"
    sess_req = urllib.request.Request(
        f"{base_url}/jmap/session",
        headers={"Authorization": auth, "Accept": "application/json"},
    )
    with urllib.request.urlopen(sess_req, timeout=15) as resp:
        session = json.load(resp)

    api_url = str(session.get("apiUrl", ""))
    download_tmpl = str(session.get("downloadUrl", ""))
    if not api_url.startswith(f"{base_url}/"):
        raise DrillError("jmap_session_wrong_api_url", "apiUrl points outside local drill server")
    if not download_tmpl.startswith(f"{base_url}/"):
        raise DrillError(
            "jmap_session_wrong_download_url", "downloadUrl points outside local drill server"
        )

    mail_account_id = (session.get("primaryAccounts") or {}).get("urn:ietf:params:jmap:mail")
    if not mail_account_id:
        raise DrillError("jmap_no_mail_account", "JMAP session returned no primary mail account")

    responses = jmap_post(
        api_url,
        auth,
        ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
        [
            ["Mailbox/get", {"accountId": mail_account_id}, "m"],
            [
                "Email/query",
                {
                    "accountId": mail_account_id,
                    "sort": [{"property": "receivedAt", "isAscending": False}],
                    "limit": 5,
                },
                "q",
            ],
            [
                "Email/get",
                {
                    "accountId": mail_account_id,
                    "#ids": {"resultOf": "q", "name": "Email/query", "path": "/ids"},
                    "properties": ["id", "blobId", "size"],
                },
                "g",
            ],
        ],
    )
    by_id = {call_id: payload for _, payload, call_id in responses}
    mailboxes = list(by_id["m"].get("list") or [])
    emails = list(by_id["g"].get("list") or [])
    if not mailboxes:
        raise DrillError("empty_mailboxes", "restored JMAP account returned 0 mailboxes")
    if not emails:
        raise DrillError("empty_emails", "restored JMAP account returned 0 emails")

    sample = emails[0]
    blob_id = str(sample.get("blobId", ""))
    expected_size = int(sample.get("size", 0))
    if not blob_id or expected_size <= 0:
        raise DrillError("invalid_email_metadata", "sampled email missing blobId or positive size")

    dl_url = (
        download_tmpl.replace("{accountId}", str(mail_account_id))
        .replace("{blobId}", blob_id)
        .replace("{name}", "drill.eml")
        .replace("{type}", "message/rfc822")
    )
    dl_req = urllib.request.Request(dl_url, headers={"Authorization": auth})
    with urllib.request.urlopen(dl_req, timeout=20) as resp:
        raw_mail = resp.read()

    if len(raw_mail) != expected_size:
        raise DrillError(
            "blob_size_mismatch",
            f"downloaded RFC822 blob size {len(raw_mail)} != expected {expected_size}",
        )

    parsed = email.parser.BytesHeaderParser().parsebytes(raw_mail)
    if not any(parsed.get(hdr) for hdr in ("From", "Date", "Subject", "Message-ID")):
        raise DrillError("invalid_rfc822_headers", "downloaded blob missing standard mail headers")

    return len(mailboxes), len(emails), len(raw_mail)


def cmd_verify(args: argparse.Namespace) -> int:
    install_termination_handler()
    work_dir = Path(args.work_dir)
    health_dir = Path(args.health_dir)
    blobs_mount = Path(args.blobs_mount_path)
    stalwart_cfg = work_dir / "stalwart.json"
    snapshot_meta_path = work_dir / "snapshot.json"
    short_id: str | None = None

    try:
        # 1. Verify kernel network namespace isolation (PrivateNetwork=true -> lo only).
        ifaces = sorted(name for _, name in socket.if_nameindex())
        if ifaces != ["lo"]:
            raise DrillError("network_sandbox_breach", f"expected only ['lo'], saw {ifaces}")

        # 2. Verify host DNS resolver config is neutralized when configured.
        if args.resolv_conf_path:
            resolv = Path(args.resolv_conf_path)
            if resolv.exists() and resolv.read_bytes():
                raise DrillError("dns_sandbox_breach", f"{resolv} is unexpectedly non-empty")

        # 3. Verify live data, secret, and host IPC directories are masked empty.
        assert_masked_paths(args.masked_paths or [])

        # 4. Verify restored BlobStore is mounted read-only and matches fetched blob count.
        snapshot_meta = json.loads(snapshot_meta_path.read_text(encoding="utf-8"))
        short_id = str(snapshot_meta["short_id"])
        expected_blobs = int(snapshot_meta["blob_count"])
        actual_blobs = count_files(blobs_mount)
        if actual_blobs <= 0 or actual_blobs != expected_blobs:
            raise DrillError(
                "blob_mount_mismatch",
                f"restored BlobStore file count {actual_blobs} != {expected_blobs}",
            )
        probe_file = blobs_mount / ".drill-ro-probe"
        try:
            probe_file.write_text("x", encoding="utf-8")
        except OSError:
            pass
        else:
            probe_file.unlink(missing_ok=True)
            raise DrillError("blob_mount_writable", "restored BlobStore mount is writable")

        port = int(args.port)
        base_url = f"http://127.0.0.1:{port}"
        admin_pw = secrets.token_hex(24)

        rec_proc = spawn_stalwart(
            stalwart_bin=args.stalwart_bin,
            stalwart_cfg=stalwart_cfg,
            public_url=base_url,
            admin_pw=admin_pw,
            port=port,
            recovery=True,
            stalwart_user=args.stalwart_user,
        )
        try:
            wait_stalwart_ready(rec_proc, base_url, "recovery")
            drill_token, stats = sanitize_and_issue_drill_key(
                base_url=base_url,
                admin_pw=admin_pw,
                target_email=args.account_email,
                expected_blobs_dir=str(blobs_mount),
                listen_port=port,
            )
        finally:
            stop_stalwart(rec_proc)

        norm_proc = spawn_stalwart(
            stalwart_bin=args.stalwart_bin,
            stalwart_cfg=stalwart_cfg,
            public_url=base_url,
            admin_pw=admin_pw,
            port=port,
            recovery=False,
            stalwart_user=args.stalwart_user,
        )
        try:
            wait_stalwart_ready(norm_proc, base_url, "normal")
            mailbox_count, sampled_emails, verified_blob_bytes = verify_jmap_read(
                base_url, drill_token
            )
        finally:
            stop_stalwart(norm_proc)

        # Require complete plaintext cleanup BEFORE recording drill success.
        cleaned = cleanup_work_artifacts(work_dir)
        if not cleaned:
            raise DrillError(
                "post_verify_cleanup_failed",
                "restored drill artifacts remained after cleanup",
            )

        summary = {
            "blob_count": expected_blobs,
            "email_count_sampled": sampled_emails,
            "mailbox_count": mailbox_count,
            "snapshot_id": short_id,
            "snapshot_time": str(snapshot_meta["time"]),
            "verified_at": utc_now_iso(),
            "verified_blob_bytes": verified_blob_bytes,
        }
        atomic_write(
            health_dir / "mail-r2-restore-drill.json",
            json.dumps(summary, indent=2, sort_keys=True) + "\n",
            mode=0o644,
        )
        record_attempt(
            health_dir,
            stage="verify",
            status="ok",
            cleanup_ok=True,
            snapshot_id=short_id,
            error_code=None,
        )
        print(
            f"verified R2 mail snapshot {short_id}: "
            f"mailboxes={mailbox_count}, sampled_emails={sampled_emails}, "
            f"verified_blob_bytes={verified_blob_bytes}, sanitized={stats}, cleanup_ok=True",
            flush=True,
        )
        return 0
    except BaseException as exc:
        cleaned = cleanup_work_artifacts(work_dir)
        err_code = exc.code if isinstance(exc, DrillError) else type(exc).__name__
        record_attempt(
            health_dir,
            stage="verify",
            status="failed",
            cleanup_ok=cleaned,
            snapshot_id=short_id,
            error_code=err_code,
        )
        if isinstance(exc, DrillError):
            print(f"mail-restore-drill verify failed: {exc} (cleanup_ok={cleaned})", file=sys.stderr)
            return 1
        raise


def cmd_cleanup(args: argparse.Namespace) -> int:
    work_dir = Path(args.work_dir)
    cleaned = cleanup_work_artifacts(work_dir)
    if not cleaned:
        print(f"mail-restore-drill cleanup failed under {work_dir}", file=sys.stderr)
        return 1
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_fetch = sub.add_parser("fetch", help="Restore latest mail snapshot from R2 into isolated work dir")
    p_fetch.add_argument("--work-dir", required=True)
    p_fetch.add_argument("--health-dir", default="")
    p_fetch.add_argument("--repo-file", required=True)
    p_fetch.add_argument("--password-file", required=True)
    p_fetch.add_argument("--repo-url-regex", default=DEFAULT_R2_MAIL_REPO_REGEX)
    p_fetch.add_argument("--max-restore-bytes", type=int, default=10 * 1024 * 1024 * 1024)
    p_fetch.add_argument("--min-free-bytes", type=int, default=20 * 1024 * 1024 * 1024)
    p_fetch.add_argument("--owner", default="stalwart-drill:stalwart-drill")
    p_fetch.add_argument("--masked-path", action="append", dest="masked_paths")

    p_verify = sub.add_parser("verify", help="Boot air-gapped Stalwart against restored R2 data and read a mail")
    p_verify.add_argument("--work-dir", required=True)
    p_verify.add_argument("--health-dir", required=True)
    p_verify.add_argument("--blobs-mount-path", default="/srv/stalwart/blobs")
    p_verify.add_argument("--resolv-conf-path", default="/etc/resolv.conf")
    p_verify.add_argument("--account-email", default="me@jungbl33.com")
    p_verify.add_argument("--port", type=int, default=8081)
    p_verify.add_argument("--stalwart-bin", default="stalwart")
    p_verify.add_argument("--stalwart-user", default="stalwart-drill")
    p_verify.add_argument("--masked-path", action="append", dest="masked_paths")

    p_cleanup = sub.add_parser("cleanup", help="Remove restored drill artifacts under work dir")
    p_cleanup.add_argument("--work-dir", required=True)

    args = parser.parse_args(argv)
    if args.command == "fetch":
        return cmd_fetch(args)
    if args.command == "verify":
        return cmd_verify(args)
    if args.command == "cleanup":
        return cmd_cleanup(args)
    raise AssertionError(f"unexpected command: {args.command}")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
