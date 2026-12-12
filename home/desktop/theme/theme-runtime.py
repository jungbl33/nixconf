from __future__ import annotations

import argparse
from collections.abc import Callable, Sequence
from dataclasses import dataclass
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time


FRONTIER_ENTRY_RE = re.compile(r"^[A-Za-z0-9_.-]+:[0-9a-f]{64}$")
HEX_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
PALETTE_KEYS = (
    "primary",
    "on_primary",
    "background",
    "on_background",
    "surface",
    "on_surface",
    "error",
)


@dataclass(frozen=True)
class ReceiptSnapshot:
    identity: str
    frontier: list[str]
    sha256: str


def _is_schema_v1(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value == 1


def frontier_is_valid(value: object) -> bool:
    if not isinstance(value, list):
        return False
    if not all(
        isinstance(item, str) and FRONTIER_ENTRY_RE.fullmatch(item) is not None
        for item in value
    ):
        return False
    return value == sorted(set(value))


def receipt_is_valid(document: object, inspector_sha256: str) -> bool:
    if not isinstance(document, dict):
        return False
    if not _is_schema_v1(document.get("schema")):
        return False
    if document.get("mode") not in ("dark", "light"):
        return False
    palette = document.get("palette")
    if not isinstance(palette, dict):
        return False
    for key in PALETTE_KEYS:
        color = palette.get(key)
        if not isinstance(color, str) or HEX_COLOR_RE.fullmatch(color) is None:
            return False
    if not frontier_is_valid(document.get("frontier")):
        return False
    return document.get("inspector_sha256") == inspector_sha256


def bootstrap_status_is_valid(
    document: object,
    inspector_sha256: str,
    expected_frontier: Sequence[str],
) -> bool:
    if not isinstance(document, dict):
        return False
    if not _is_schema_v1(document.get("schema")):
        return False
    if document.get("inspector_sha256") != inspector_sha256:
        return False
    receipt_sha256 = document.get("receipt_sha256")
    if not isinstance(receipt_sha256, str) or SHA256_RE.fullmatch(receipt_sha256) is None:
        return False
    if not frontier_is_valid(document.get("frontier")):
        return False
    return document.get("frontier") == list(expected_frontier)


def read_regular_file(path: Path) -> tuple[bytes, str] | None:
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        descriptor = os.open(path, flags)
    except OSError:
        return None
    stream = None
    try:
        file_stat = os.fstat(descriptor)
        if not stat.S_ISREG(file_stat.st_mode):
            return None
        stream = os.fdopen(descriptor, "rb")
        descriptor = -1
        raw = stream.read()
    except OSError:
        return None
    finally:
        if stream is not None:
            stream.close()
        elif descriptor >= 0:
            os.close(descriptor)
    identity = f"{file_stat.st_dev}:{file_stat.st_ino}:{file_stat.st_mtime_ns}:{file_stat.st_size}"
    return raw, identity


def read_valid_receipt(
    receipt_path: Path,
    inspector_sha256: str,
) -> ReceiptSnapshot | None:
    loaded = read_regular_file(receipt_path)
    if loaded is None:
        return None
    raw, identity = loaded
    try:
        document = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not receipt_is_valid(document, inspector_sha256):
        return None
    return ReceiptSnapshot(
        identity=identity,
        frontier=list(document["frontier"]),
        sha256=hashlib.sha256(raw).hexdigest(),
    )


def atomic_write_bytes(target: Path, payload: bytes, prefix: str) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    descriptor, staged_name = tempfile.mkstemp(prefix=prefix, dir=target.parent)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(payload)
        os.replace(staged_name, target)
    except BaseException:
        try:
            os.unlink(staged_name)
        except OSError:
            pass
        raise


def encode_json(document: object) -> bytes:
    return (json.dumps(document, indent=2) + "\n").encode("utf-8")


def load_frontier_inspector(
    inspector_path: Path,
) -> Callable[[Path, Sequence[str]], list[str]]:
    module_name = "nixconf_community_cache_ready"
    spec = importlib.util.spec_from_file_location(module_name, inspector_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Failed to load cache inspector: {inspector_path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module.current_frontier


def parse_community_ids(raw: str) -> list[str]:
    return [item for item in raw.split(",") if item]


def sync_gtk_appearance(noctalia_bin: Path, gtk_apply_script: Path) -> None:
    # Noctalia writes GSettings asynchronously while resolving a theme. Query
    # the mode only when this terminal hook runs, after every local leaf has
    # rendered, so an earlier wallpaper transition cannot reapply a stale mode.
    result = subprocess.run(
        [str(noctalia_bin), "msg", "theme-mode-get"],
        capture_output=True,
        text=True,
        check=True,
    )
    mode = result.stdout.strip()
    if mode not in ("dark", "light"):
        raise RuntimeError(f"Noctalia returned an invalid resolved theme mode: {mode}")
    subprocess.run(["bash", str(gtk_apply_script), mode], check=True)


def publish_receipt(
    *,
    state_dir: Path,
    noctalia_bin: Path,
    gtk_apply_script: Path,
    inspector_sha256: str,
    community_ids: Sequence[str],
    frontier_fn: Callable[[Path, Sequence[str]], list[str]],
) -> None:
    cache_dir = state_dir / "community-templates"
    final_path = state_dir / "theme-apply-receipt.json"
    staged_path = state_dir / "theme-apply-receipt.json.next"
    status_path = state_dir / "theme-bootstrap-status.json"

    frontier = sorted(set(frontier_fn(cache_dir, community_ids)))
    staged_loaded = read_regular_file(staged_path)
    if staged_loaded is None:
        raise RuntimeError(f"Staged theme receipt is missing or not a regular file: {staged_path}")
    staged_raw, _ = staged_loaded
    staged_doc = json.loads(staged_raw)
    if not isinstance(staged_doc, dict):
        raise RuntimeError("Staged theme receipt must be a JSON object")

    published_doc = {
        **staged_doc,
        "frontier": frontier,
        "inspector_sha256": inspector_sha256,
    }
    if not receipt_is_valid(published_doc, inspector_sha256):
        raise RuntimeError("Rendered theme receipt failed schema validation")

    published_bytes = encode_json(published_doc)
    receipt_sha256 = hashlib.sha256(published_bytes).hexdigest()

    # Run the terminal GTK appearance hook after GTK3/GTK4 leaves have rendered
    # and before publishing the receipt so consumers observe a coherent apply.
    sync_gtk_appearance(noctalia_bin, gtk_apply_script)

    atomic_write_bytes(
        final_path,
        published_bytes,
        prefix=f"{final_path.name}.nixconf-publish.",
    )
    try:
        staged_path.unlink()
    except FileNotFoundError:
        pass

    # Keep an already-valid bootstrap proof correlated with later normal palette
    # receipts only while the exact cache frontier is unchanged.
    status_loaded = read_regular_file(status_path)
    if status_loaded is None:
        return
    status_raw, _ = status_loaded
    try:
        status_doc = json.loads(status_raw)
    except (UnicodeDecodeError, json.JSONDecodeError):
        return
    if bootstrap_status_is_valid(status_doc, inspector_sha256, frontier):
        updated_status = {**status_doc, "receipt_sha256": receipt_sha256}
        atomic_write_bytes(
            status_path,
            encode_json(updated_status),
            prefix=f"{status_path.name}.nixconf-publish.",
        )


def ensure_bat_config(config_home: Path) -> None:
    bat_config = config_home / "bat" / "config"
    bat_mapping = f"--map-syntax={config_home / 'ghostty' / 'config'}:Ghostty Config"
    bat_config.parent.mkdir(parents=True, exist_ok=True)
    try:
        descriptor = os.open(
            bat_config,
            os.O_CREAT | os.O_EXCL | os.O_WRONLY,
            0o600,
        )
        os.close(descriptor)
    except FileExistsError:
        pass
    except OSError:
        print(
            "Bat config could not be initialized; its community hook may be degraded",
            file=sys.stderr,
        )
        return

    loaded = read_regular_file(bat_config)
    if loaded is None:
        print(
            "Bat config is not a readable mutable regular file; its community hook may be degraded",
            file=sys.stderr,
        )
        return
    raw, _ = loaded
    try:
        existing = raw.decode("utf-8")
    except UnicodeDecodeError:
        print(
            "Bat config is not valid UTF-8; preserving it untouched",
            file=sys.stderr,
        )
        return
    if bat_mapping not in existing.splitlines():
        prefix = "\n" if existing and not existing.endswith("\n") else ""
        flags = os.O_WRONLY | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)
        descriptor = -1
        stream = None
        try:
            descriptor = os.open(bat_config, flags)
            if not stat.S_ISREG(os.fstat(descriptor).st_mode):
                print(
                    "Bat config is not a mutable regular file; its community hook may be degraded",
                    file=sys.stderr,
                )
                return
            stream = os.fdopen(descriptor, "w", encoding="utf-8")
            descriptor = -1
            stream.write(f"{prefix}{bat_mapping}\n")
        except OSError:
            print(
                "Bat config could not be updated; its community hook may be degraded",
                file=sys.stderr,
            )
        finally:
            if stream is not None:
                stream.close()
            elif descriptor >= 0:
                os.close(descriptor)


def ensure_fastfetch_config(config_home: Path) -> None:
    fastfetch_config = config_home / "fastfetch" / "config.jsonc"
    if fastfetch_config.is_symlink() or (
        fastfetch_config.exists() and not fastfetch_config.is_file()
    ):
        print(
            "Fastfetch config is not a mutable regular file; only its community hook may be degraded",
            file=sys.stderr,
        )
        return
    if fastfetch_config.exists():
        return
    fastfetch_config.parent.mkdir(parents=True, exist_ok=True)
    descriptor, staged_name = tempfile.mkstemp(
        prefix=".nixconf-fastfetch.",
        dir=fastfetch_config.parent,
    )
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write("{}\n")
        try:
            os.link(staged_name, fastfetch_config)
        except FileExistsError:
            print(
                "Fastfetch config appeared during initialization; preserving the existing path",
                file=sys.stderr,
            )
    finally:
        try:
            os.unlink(staged_name)
        except OSError:
            pass


def publish_bootstrap_status(
    *,
    receipt_path: Path,
    bootstrap_status_path: Path,
    inspector_sha256: str,
    expected_frontier: list[str],
) -> bool:
    snapshot = read_valid_receipt(receipt_path, inspector_sha256)
    if snapshot is None or snapshot.frontier != expected_frontier:
        return False
    payload = {
        "schema": 1,
        "frontier": expected_frontier,
        "inspector_sha256": inspector_sha256,
        "receipt_sha256": snapshot.sha256,
    }
    atomic_write_bytes(
        bootstrap_status_path,
        encode_json(payload),
        prefix=f"{bootstrap_status_path.name}.nixconf-publish.",
    )
    return True


def run_noctalia_apply(noctalia_bin: Path) -> bool:
    try:
        result = subprocess.run(
            [str(noctalia_bin), "msg", "templates-apply"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    except OSError:
        return False
    return result.returncode == 0


def run_bootstrap(
    *,
    config_home: Path,
    state_dir: Path,
    inspector_sha256: str,
    community_ids: Sequence[str],
    frontier_fn: Callable[[Path, Sequence[str]], list[str]],
    apply_fn: Callable[[], bool],
    sleep_fn: Callable[[float], None] = time.sleep,
    max_attempts: int = 90,
) -> int:
    ensure_bat_config(config_home)
    ensure_fastfetch_config(config_home)

    cache_dir = state_dir / "community-templates"
    receipt_path = state_dir / "theme-apply-receipt.json"
    bootstrap_status_path = state_dir / "theme-bootstrap-status.json"

    completed_frontier: set[str] = set()
    missing_once_frontier: set[str] = set()
    request_pending = False
    pending_receipt_identity = ""
    pending_current_frontier: frozenset[str] = frozenset()
    status_published_frontier: tuple[str, ...] | None = None
    selected_count = len(community_ids)
    current_frontier_list: list[str] = []
    has_new_current_frontier = False

    for _ in range(max_attempts):
        if request_pending:
            published = read_valid_receipt(receipt_path, inspector_sha256)
            if published is not None and published.identity != pending_receipt_identity:
                # Complete only generations that were current both when the request
                # was sent and when the terminal receipt sampled cache state.
                completed_frontier.update(
                    pending_current_frontier.intersection(published.frontier)
                )
                request_pending = False
                pending_receipt_identity = ""
                pending_current_frontier = frozenset()

        try:
            current_frontier_list = sorted(set(frontier_fn(cache_dir, community_ids)))
        except Exception:
            current_frontier_list = []
        current_set = frozenset(current_frontier_list)

        # Require two consecutive misses before forgetting a completed generation
        # so a non-atomic cache metadata rewrite does not churn every global hook.
        next_completed: set[str] = set()
        next_missing_once: set[str] = set()
        for entry in completed_frontier:
            if entry in current_set:
                next_completed.add(entry)
            elif entry not in missing_once_frontier:
                next_completed.add(entry)
                next_missing_once.add(entry)
        completed_frontier = next_completed
        missing_once_frontier = next_missing_once

        has_new_current_frontier = not current_set.issubset(completed_frontier)

        if not request_pending and has_new_current_frontier:
            before = read_valid_receipt(receipt_path, inspector_sha256)
            before_identity = before.identity if before is not None else ""
            if apply_fn():
                request_pending = True
                pending_receipt_identity = before_identity
                pending_current_frontier = current_set

        current_key = tuple(current_frontier_list)
        if (
            len(current_frontier_list) == selected_count
            and not request_pending
            and not has_new_current_frontier
            and status_published_frontier != current_key
        ):
            if publish_bootstrap_status(
                receipt_path=receipt_path,
                bootstrap_status_path=bootstrap_status_path,
                inspector_sha256=inspector_sha256,
                expected_frontier=current_frontier_list,
            ):
                status_published_frontier = current_key

        sleep_fn(1.0)

    if (
        len(current_frontier_list) != selected_count
        or request_pending
        or has_new_current_frontier
    ):
        unready_count = selected_count - len(current_frontier_list)
        print(
            "Noctalia community template observation window ended: "
            f"ready={len(current_frontier_list)} unready={unready_count}",
            file=sys.stderr,
        )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)

    publish_cmd = subparsers.add_parser("publish-receipt")
    publish_cmd.add_argument("--state-dir", type=Path, required=True)
    publish_cmd.add_argument("--noctalia-bin", type=Path, required=True)
    publish_cmd.add_argument("--gtk-apply-script", type=Path, required=True)
    publish_cmd.add_argument("--inspector-path", type=Path, required=True)
    publish_cmd.add_argument("--inspector-sha256", required=True)
    publish_cmd.add_argument("--community-ids", required=True)

    apply_cmd = subparsers.add_parser("apply-community")
    apply_cmd.add_argument("--config-home", type=Path, required=True)
    apply_cmd.add_argument("--state-dir", type=Path, required=True)
    apply_cmd.add_argument("--noctalia-bin", type=Path, required=True)
    apply_cmd.add_argument("--inspector-path", type=Path, required=True)
    apply_cmd.add_argument("--inspector-sha256", required=True)
    apply_cmd.add_argument("--community-ids", required=True)
    apply_cmd.add_argument("--max-attempts", type=int, default=90)

    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    frontier_fn = load_frontier_inspector(args.inspector_path)
    community_ids = parse_community_ids(args.community_ids)

    if args.command == "publish-receipt":
        try:
            publish_receipt(
                state_dir=args.state_dir,
                noctalia_bin=args.noctalia_bin,
                gtk_apply_script=args.gtk_apply_script,
                inspector_sha256=args.inspector_sha256,
                community_ids=community_ids,
                frontier_fn=frontier_fn,
            )
        except (OSError, RuntimeError, ValueError, subprocess.CalledProcessError) as exc:
            print(str(exc), file=sys.stderr)
            return 1
        return 0

    return run_bootstrap(
        config_home=args.config_home,
        state_dir=args.state_dir,
        inspector_sha256=args.inspector_sha256,
        community_ids=community_ids,
        frontier_fn=frontier_fn,
        apply_fn=lambda: run_noctalia_apply(args.noctalia_bin),
        max_attempts=args.max_attempts,
    )


if __name__ == "__main__":
    raise SystemExit(main())
