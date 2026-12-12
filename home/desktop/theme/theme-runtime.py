from __future__ import annotations

import argparse
from collections.abc import Callable, Iterator, Sequence
import contextlib
from dataclasses import dataclass
import fcntl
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
from typing import IO, Any


FRONTIER_ENTRY_RE = re.compile(r"^[A-Za-z0-9_.-]+:[0-9a-f]{64}$")
HEX_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
SUBPROCESS_TIMEOUT_SECONDS = 15.0
MAX_PENDING_APPLY_TICKS = 15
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
class ParsedReceipt:
    mode: str
    palette: dict[str, str]
    frontier: list[str]
    inspector_sha256: str


@dataclass(frozen=True)
class ReceiptSnapshot:
    identity: str
    frontier: list[str]
    sha256: str


@dataclass
class PendingApply:
    before_receipt_identity: str
    frontier: frozenset[str]
    attempts_waited: int = 0


def _is_schema_v1(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value == 1


def parse_frontier(value: object) -> list[str] | None:
    if not isinstance(value, list):
        return None
    items: list[str] = []
    for item in value:
        if not isinstance(item, str) or FRONTIER_ENTRY_RE.fullmatch(item) is None:
            return None
        items.append(item)
    if items != sorted(set(items)):
        return None
    return items


def _validated_palette(value: object) -> dict[str, str] | None:
    if not isinstance(value, dict):
        return None
    palette: dict[str, str] = {}
    for key in PALETTE_KEYS:
        color = value.get(key)
        if not isinstance(color, str) or HEX_COLOR_RE.fullmatch(color) is None:
            return None
        palette[key] = color
    return palette


def parse_receipt(document: object, inspector_sha256: str) -> ParsedReceipt | None:
    if SHA256_RE.fullmatch(inspector_sha256) is None:
        return None
    if not isinstance(document, dict):
        return None
    if not _is_schema_v1(document.get("schema")):
        return None
    mode = document.get("mode")
    if mode not in ("dark", "light"):
        return None
    palette = _validated_palette(document.get("palette"))
    if palette is None:
        return None
    frontier = parse_frontier(document.get("frontier"))
    if frontier is None:
        return None
    if document.get("inspector_sha256") != inspector_sha256:
        return None
    return ParsedReceipt(
        mode=mode,
        palette=palette,
        frontier=frontier,
        inspector_sha256=inspector_sha256,
    )


def bootstrap_status_is_valid(
    document: object,
    inspector_sha256: str,
    expected_frontier: Sequence[str],
) -> bool:
    if SHA256_RE.fullmatch(inspector_sha256) is None:
        return False
    if not isinstance(document, dict):
        return False
    if not _is_schema_v1(document.get("schema")):
        return False
    if document.get("inspector_sha256") != inspector_sha256:
        return False
    receipt_sha256 = document.get("receipt_sha256")
    if not isinstance(receipt_sha256, str) or SHA256_RE.fullmatch(receipt_sha256) is None:
        return False
    frontier = parse_frontier(document.get("frontier"))
    return frontier is not None and frontier == list(expected_frontier)


@contextlib.contextmanager
def _open_regular_file(
    path: Path,
    flags: int,
    stream_mode: str,
    *,
    encoding: str | None = None,
) -> Iterator[tuple[IO[Any], os.stat_result]]:
    descriptor = os.open(
        path,
        flags | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0),
    )
    stream: IO[Any] | None = None
    try:
        file_stat = os.fstat(descriptor)
        if not stat.S_ISREG(file_stat.st_mode):
            raise OSError(f"Path is not a regular file: {path}")
        stream = os.fdopen(descriptor, stream_mode, encoding=encoding)
        descriptor = -1
        yield stream, file_stat
    finally:
        if stream is not None:
            stream.close()
        elif descriptor >= 0:
            os.close(descriptor)


def read_regular_file(path: Path) -> tuple[bytes, str] | None:
    try:
        with _open_regular_file(path, os.O_RDONLY, "rb") as (stream, file_stat):
            raw = stream.read()
    except OSError:
        return None
    identity = f"{file_stat.st_dev}:{file_stat.st_ino}:{file_stat.st_mtime_ns}:{file_stat.st_size}"
    return raw, identity


def read_json_regular_file(path: Path) -> tuple[dict[str, object], bytes, str] | None:
    loaded = read_regular_file(path)
    if loaded is None:
        return None
    raw, identity = loaded
    try:
        document = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(document, dict):
        return None
    return document, raw, identity


def read_valid_receipt(
    receipt_path: Path,
    inspector_sha256: str,
) -> ReceiptSnapshot | None:
    loaded = read_json_regular_file(receipt_path)
    if loaded is None:
        return None
    document, raw, identity = loaded
    parsed = parse_receipt(document, inspector_sha256)
    if parsed is None:
        return None
    return ReceiptSnapshot(
        identity=identity,
        frontier=parsed.frontier,
        sha256=hashlib.sha256(raw).hexdigest(),
    )


@contextlib.contextmanager
def _theme_state_lock(state_dir: Path) -> Iterator[None]:
    state_dir.mkdir(parents=True, exist_ok=True)
    lock_path = state_dir / ".theme-state.lock"
    flags = os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0)
    descriptor = os.open(lock_path, flags, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise OSError(f"Theme state lock is not a regular file: {lock_path}")
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def atomic_write_bytes(target: Path, payload: bytes, prefix: str) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    descriptor, staged_name = tempfile.mkstemp(prefix=prefix, dir=target.parent)
    try:
        try:
            stream = os.fdopen(descriptor, "wb")
        except BaseException:
            os.close(descriptor)
            raise
        with stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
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
) -> tuple[Callable[[Path, Sequence[str]], list[str]], str]:
    inspector_sha256 = hashlib.sha256(inspector_path.read_bytes()).hexdigest()
    module_name = "nixconf_community_cache_ready"
    spec = importlib.util.spec_from_file_location(module_name, inspector_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Failed to load cache inspector: {inspector_path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module.current_frontier, inspector_sha256


def parse_community_ids(raw: str) -> list[str]:
    return list(dict.fromkeys(item for item in raw.split(",") if item))


def sync_gtk_appearance(noctalia_bin: Path, gtk_apply_script: Path) -> None:
    # Noctalia writes GSettings asynchronously while resolving a theme. Query
    # the mode only when this terminal hook runs, after every local leaf has
    # rendered, so an earlier wallpaper transition cannot reapply a stale mode.
    result = subprocess.run(
        [str(noctalia_bin), "msg", "theme-mode-get"],
        stdout=subprocess.PIPE,
        text=True,
        check=True,
        timeout=SUBPROCESS_TIMEOUT_SECONDS,
    )
    mode = result.stdout.strip()
    if mode not in ("dark", "light"):
        raise RuntimeError(f"Noctalia returned an invalid resolved theme mode: {mode}")
    subprocess.run(
        ["bash", str(gtk_apply_script), mode],
        check=True,
        timeout=SUBPROCESS_TIMEOUT_SECONDS,
    )


def publish_receipt(
    *,
    state_dir: Path,
    noctalia_bin: Path,
    gtk_apply_script: Path,
    inspector_sha256: str,
    community_ids: Sequence[str],
    frontier_fn: Callable[[Path, Sequence[str]], list[str]],
) -> None:
    if SHA256_RE.fullmatch(inspector_sha256) is None:
        raise ValueError(f"Invalid inspector sha256: {inspector_sha256}")

    cache_dir = state_dir / "community-templates"
    final_path = state_dir / "theme-apply-receipt.json"
    staged_path = state_dir / "theme-apply-receipt.json.next"
    status_path = state_dir / "theme-bootstrap-status.json"

    frontier = parse_frontier(sorted(set(frontier_fn(cache_dir, community_ids))))
    if frontier is None:
        raise RuntimeError("Cache inspector returned an invalid community frontier")

    staged_loaded = read_json_regular_file(staged_path)
    if staged_loaded is None:
        raise RuntimeError(f"Staged theme receipt is missing or invalid JSON object: {staged_path}")
    staged_doc, _, _ = staged_loaded

    palette = _validated_palette(staged_doc.get("palette"))
    mode = staged_doc.get("mode")
    if not _is_schema_v1(staged_doc.get("schema")) or mode not in ("dark", "light") or palette is None:
        raise RuntimeError("Rendered theme receipt failed schema validation")

    published_doc: dict[str, object] = {
        "schema": 1,
        "mode": mode,
        "palette": palette,
        "frontier": frontier,
        "inspector_sha256": inspector_sha256,
    }

    published_bytes = encode_json(published_doc)
    receipt_sha256 = hashlib.sha256(published_bytes).hexdigest()

    # Run the terminal GTK appearance hook after GTK3/GTK4 leaves have rendered
    # and before publishing the receipt so consumers observe a coherent apply.
    sync_gtk_appearance(noctalia_bin, gtk_apply_script)

    with _theme_state_lock(state_dir):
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
        status_loaded = read_json_regular_file(status_path)
        if status_loaded is None:
            return
        status_doc, _, _ = status_loaded
        if bootstrap_status_is_valid(status_doc, inspector_sha256, frontier):
            updated_status = {
                "schema": 1,
                "frontier": frontier,
                "inspector_sha256": inspector_sha256,
                "receipt_sha256": receipt_sha256,
            }
            atomic_write_bytes(
                status_path,
                encode_json(updated_status),
                prefix=f"{status_path.name}.nixconf-publish.",
            )


def ensure_bat_config(config_home: Path) -> None:
    bat_config = config_home / "bat" / "config"
    bat_mapping = f"--map-syntax={config_home / 'ghostty' / 'config'}:Ghostty Config"
    try:
        bat_config.parent.mkdir(parents=True, exist_ok=True)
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
        try:
            with _open_regular_file(
                bat_config,
                os.O_WRONLY | os.O_APPEND,
                "w",
                encoding="utf-8",
            ) as (stream, _):
                stream.write(f"{prefix}{bat_mapping}\n")
        except OSError:
            print(
                "Bat config could not be updated; its community hook may be degraded",
                file=sys.stderr,
            )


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
    staged_name: str | None = None
    try:
        fastfetch_config.parent.mkdir(parents=True, exist_ok=True)
        descriptor, staged_name = tempfile.mkstemp(
            prefix=".nixconf-fastfetch.",
            dir=fastfetch_config.parent,
        )
        try:
            stream = os.fdopen(descriptor, "w", encoding="utf-8")
        except BaseException:
            os.close(descriptor)
            raise
        with stream:
            stream.write("{}\n")
        try:
            os.link(staged_name, fastfetch_config)
        except FileExistsError:
            print(
                "Fastfetch config appeared during initialization; preserving the existing path",
                file=sys.stderr,
            )
    except OSError:
        print(
            "Fastfetch config could not be initialized; only its community hook may be degraded",
            file=sys.stderr,
        )
    finally:
        if staged_name is not None:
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
    try:
        with _theme_state_lock(bootstrap_status_path.parent):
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
    except OSError as exc:
        print(
            f"Failed to publish Noctalia bootstrap status {bootstrap_status_path}: {exc}",
            file=sys.stderr,
        )
        return False
    return True


def run_noctalia_apply(noctalia_bin: Path) -> bool:
    try:
        result = subprocess.run(
            [str(noctalia_bin), "msg", "templates-apply"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
            timeout=SUBPROCESS_TIMEOUT_SECONDS,
        )
    except (OSError, subprocess.TimeoutExpired):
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
    max_pending_apply_ticks: int = MAX_PENDING_APPLY_TICKS,
) -> int:
    ensure_bat_config(config_home)
    ensure_fastfetch_config(config_home)

    unique_ids = list(dict.fromkeys(community_ids))
    cache_dir = state_dir / "community-templates"
    receipt_path = state_dir / "theme-apply-receipt.json"
    bootstrap_status_path = state_dir / "theme-bootstrap-status.json"

    completed_frontier: set[str] = set()
    missing_once_frontier: set[str] = set()
    pending_apply: PendingApply | None = None
    status_published_frontier: tuple[str, ...] | None = None
    selected_count = len(unique_ids)
    current_frontier_list: list[str] = []
    has_new_current_frontier = False

    def settle_pending_apply() -> None:
        nonlocal pending_apply, status_published_frontier
        if pending_apply is None:
            return
        published = read_valid_receipt(receipt_path, inspector_sha256)
        if published is not None and published.identity != pending_apply.before_receipt_identity:
            # Complete only generations that were current both when the request
            # was sent and when the terminal receipt sampled cache state.
            completed_frontier.update(
                pending_apply.frontier.intersection(published.frontier)
            )
            pending_apply = None
            status_published_frontier = None
            return
        pending_apply.attempts_waited += 1
        if pending_apply.attempts_waited >= max_pending_apply_ticks:
            print(
                "Noctalia community template apply timed out waiting for receipt update; retrying.",
                file=sys.stderr,
            )
            pending_apply = None

    def maybe_publish_status() -> None:
        nonlocal status_published_frontier
        current_key = tuple(current_frontier_list)
        if (
            len(current_frontier_list) == selected_count
            and pending_apply is None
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

    for attempt in range(max_attempts):
        settle_pending_apply()

        try:
            current_frontier_list = sorted(set(frontier_fn(cache_dir, unique_ids)))
        except OSError:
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

        if pending_apply is None and has_new_current_frontier:
            before = read_valid_receipt(receipt_path, inspector_sha256)
            before_identity = before.identity if before is not None else ""
            if apply_fn():
                pending_apply = PendingApply(
                    before_receipt_identity=before_identity,
                    frontier=current_set,
                )

        maybe_publish_status()

        if attempt + 1 < max_attempts:
            sleep_fn(1.0)
        elif pending_apply is not None:
            sleep_fn(1.0)
            settle_pending_apply()
            has_new_current_frontier = not current_set.issubset(completed_frontier)
            maybe_publish_status()

    if (
        len(current_frontier_list) != selected_count
        or pending_apply is not None
        or has_new_current_frontier
    ):
        unready_count = selected_count - len(current_frontier_list)
        print(
            "Noctalia community template observation window ended: "
            f"ready={len(current_frontier_list)} unready={unready_count} "
            f"pending_apply={pending_apply is not None} "
            f"unapplied={has_new_current_frontier}",
            file=sys.stderr,
        )
    return 0


def _positive_int(raw: str) -> int:
    value = int(raw)
    if value < 1:
        raise argparse.ArgumentTypeError("must be >= 1")
    return value


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)

    publish_cmd = subparsers.add_parser("publish-receipt")
    publish_cmd.add_argument("--state-dir", type=Path, required=True)
    publish_cmd.add_argument("--noctalia-bin", type=Path, required=True)
    publish_cmd.add_argument("--gtk-apply-script", type=Path, required=True)
    publish_cmd.add_argument("--inspector-path", type=Path, required=True)
    publish_cmd.add_argument("--community-ids", required=True)

    apply_cmd = subparsers.add_parser("apply-community")
    apply_cmd.add_argument("--config-home", type=Path, required=True)
    apply_cmd.add_argument("--state-dir", type=Path, required=True)
    apply_cmd.add_argument("--noctalia-bin", type=Path, required=True)
    apply_cmd.add_argument("--inspector-path", type=Path, required=True)
    apply_cmd.add_argument("--community-ids", required=True)
    apply_cmd.add_argument("--max-attempts", type=_positive_int, default=90)

    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        frontier_fn, inspector_sha256 = load_frontier_inspector(args.inspector_path)
    except (OSError, RuntimeError, ImportError) as exc:
        print(str(exc), file=sys.stderr)
        return 1
    community_ids = parse_community_ids(args.community_ids)

    if args.command == "publish-receipt":
        try:
            publish_receipt(
                state_dir=args.state_dir,
                noctalia_bin=args.noctalia_bin,
                gtk_apply_script=args.gtk_apply_script,
                inspector_sha256=inspector_sha256,
                community_ids=community_ids,
                frontier_fn=frontier_fn,
            )
        except (
            OSError,
            RuntimeError,
            ValueError,
            subprocess.CalledProcessError,
            subprocess.TimeoutExpired,
        ) as exc:
            print(str(exc), file=sys.stderr)
            return 1
        return 0

    return run_bootstrap(
        config_home=args.config_home,
        state_dir=args.state_dir,
        inspector_sha256=inspector_sha256,
        community_ids=community_ids,
        frontier_fn=frontier_fn,
        apply_fn=lambda: run_noctalia_apply(args.noctalia_bin),
        max_attempts=args.max_attempts,
    )


if __name__ == "__main__":
    raise SystemExit(main())
