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
from typing import IO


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
class ReceiptSnapshot:
    identity: str
    frontier: list[str]
    sha256: str


@dataclass
class PendingApply:
    before_receipt_identity: str
    generations: dict[str, str]
    attempts_waited: int = 0


@dataclass
class _BootstrapState:
    selected_count: int
    completed: dict[str, str]
    missing_once: set[str]
    current_frontier_list: list[str]
    current: dict[str, str]
    last_failure: str = ""
    pending_apply: PendingApply | None = None
    status_published_frontier: tuple[str, ...] | None = None

    @classmethod
    def empty(cls, selected_count: int) -> _BootstrapState:
        return cls(
            selected_count=selected_count,
            completed={},
            missing_once=set(),
            current_frontier_list=[],
            current={},
        )

    @property
    def has_new_current_frontier(self) -> bool:
        return not self.current.items() <= self.completed.items()

    def settle_pending_apply(self, receipt_path: Path, inspector_sha256: str) -> None:
        if self.pending_apply is None:
            return
        published = read_valid_receipt(receipt_path, inspector_sha256)
        if published is not None and published.identity != self.pending_apply.before_receipt_identity:
            # Complete only generations that were current both when the request
            # was sent and when the terminal receipt sampled cache state.
            for entry in published.frontier:
                template_id, generation = entry.split(":", 1)
                if self.pending_apply.generations.get(template_id) == generation:
                    self.completed[template_id] = generation
            self.last_failure = ""
            self.pending_apply = None
            self.status_published_frontier = None
            return
        self.pending_apply.attempts_waited += 1
        if self.pending_apply.attempts_waited >= MAX_PENDING_APPLY_TICKS:
            self.last_failure = "receipt update timed out"
            self.pending_apply = None

    def observe_frontier(
        self,
        frontier_fn: Callable[[Path, Sequence[str]], list[str]],
        cache_dir: Path,
        unique_ids: Sequence[str],
    ) -> None:
        try:
            raw_frontier = frontier_fn(cache_dir, unique_ids)
        except OSError as exc:
            self.last_failure = f"cache inspection failed ({exc.strerror or exc})"
            self.current_frontier_list = []
            self.current = {}
            return
        parsed = parse_frontier(sorted(set(raw_frontier))) if isinstance(raw_frontier, list) else None
        if parsed is None:
            self.last_failure = "cache inspection returned an invalid frontier"
            self.current_frontier_list = []
            self.current = {}
            return
        self.current_frontier_list = parsed
        self.current = dict(entry.split(":", 1) for entry in parsed)

    def reconcile_completions(self) -> None:
        # A metadata rewrite can briefly hide a generation. A replacement
        # generation invalidates completion immediately, even on rollback.
        for template_id, generation in list(self.completed.items()):
            if template_id not in self.current and template_id not in self.missing_once:
                self.missing_once.add(template_id)
                continue
            self.missing_once.discard(template_id)
            if self.current.get(template_id) != generation:
                del self.completed[template_id]

        if self.pending_apply is not None:
            # A late receipt for an earlier generation cannot complete a rollback.
            for template_id, generation in self.current.items():
                if self.pending_apply.generations.get(template_id) != generation:
                    self.pending_apply.generations.pop(template_id, None)
            if not self.pending_apply.generations:
                self.pending_apply = None

    def maybe_publish_status(
        self,
        *,
        receipt_path: Path,
        bootstrap_status_path: Path,
        inspector_sha256: str,
    ) -> None:
        current_key = tuple(self.current_frontier_list)
        if (
            len(self.current_frontier_list) == self.selected_count
            and self.pending_apply is None
            and not self.has_new_current_frontier
            and self.status_published_frontier != current_key
        ):
            outcome, live_frontier = _publish_bootstrap_status(
                receipt_path=receipt_path,
                bootstrap_status_path=bootstrap_status_path,
                inspector_sha256=inspector_sha256,
                expected_frontier=self.current_frontier_list,
            )
            if outcome == "published":
                self.status_published_frontier = current_key
            elif outcome == "receipt_mismatch":
                live_map = (
                    dict(entry.split(":", 1) for entry in live_frontier)
                    if live_frontier is not None
                    else {}
                )
                self.completed = {
                    tid: gen
                    for tid, gen in self.completed.items()
                    if live_map.get(tid) == gen
                }
                self.last_failure = "receipt drifted before bootstrap status publish"
            else:
                self.last_failure = "failed to write bootstrap status"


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


def parse_receipt(document: object, inspector_sha256: str) -> list[str] | None:
    if SHA256_RE.fullmatch(inspector_sha256) is None:
        return None
    if not isinstance(document, dict):
        return None
    if not _is_schema_v1(document.get("schema")):
        return None
    if document.get("mode") not in ("dark", "light"):
        return None
    if _validated_palette(document.get("palette")) is None:
        return None
    frontier = parse_frontier(document.get("frontier"))
    if frontier is None:
        return None
    if document.get("inspector_sha256") != inspector_sha256:
        return None
    return frontier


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
def _open_regular_readonly(path: Path) -> Iterator[tuple[IO[bytes], os.stat_result]]:
    descriptor = os.open(
        path,
        os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0),
    )
    stream: IO[bytes] | None = None
    try:
        file_stat = os.fstat(descriptor)
        if not stat.S_ISREG(file_stat.st_mode):
            raise OSError(f"Path is not a regular file: {path}")
        stream = os.fdopen(descriptor, "rb")
        descriptor = -1
        yield stream, file_stat
    finally:
        if stream is not None:
            stream.close()
        elif descriptor >= 0:
            os.close(descriptor)


def read_regular_file(path: Path) -> tuple[bytes, str] | None:
    try:
        with _open_regular_readonly(path) as (stream, file_stat):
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
    frontier = parse_receipt(document, inspector_sha256)
    if frontier is None:
        return None
    return ReceiptSnapshot(
        identity=identity,
        frontier=frontier,
        sha256=hashlib.sha256(raw).hexdigest(),
    )


@contextlib.contextmanager
def _lock_file(state_dir: Path, filename: str) -> Iterator[None]:
    state_dir.mkdir(parents=True, exist_ok=True)
    lock_path = state_dir / filename
    flags = os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0)
    descriptor = os.open(lock_path, flags, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise OSError(f"Theme lock is not a regular file: {lock_path}")
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def _theme_state_lock(state_dir: Path) -> contextlib.AbstractContextManager[None]:
    return _lock_file(state_dir, ".theme-state.lock")


def _gtk_sync_lock(state_dir: Path) -> contextlib.AbstractContextManager[None]:
    # Lock ordering is strictly _gtk_sync_lock -> _theme_state_lock so
    # overlapping publishers serialize GTK appearance writes and receipt
    # publication without blocking new staged claims during subprocess waits.
    return _lock_file(state_dir, ".theme-gtk-sync.lock")


def _unlink_regular_if_present(path: Path) -> None:
    try:
        file_stat = path.lstat()
    except FileNotFoundError:
        return
    if stat.S_ISREG(file_stat.st_mode):
        try:
            path.unlink()
        except FileNotFoundError:
            pass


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


@contextlib.contextmanager
def _claim_receipt(staged_path: Path, claim_path: Path) -> Iterator[tuple[IO[bytes], os.stat_result]]:
    state_dir = staged_path.parent
    # Keep the claimed inode open until publication. Another hook can replace
    # it during GTK sync, but cannot recycle its identity while it is open.
    with contextlib.ExitStack() as stack:
        with _theme_state_lock(state_dir):
            if not stat.S_ISREG(staged_path.lstat().st_mode):
                raise RuntimeError("Staged theme receipt is not a regular file")
            os.replace(staged_path, claim_path)
            stream, claim = stack.enter_context(_open_regular_readonly(claim_path))

        try:
            yield stream, claim
        finally:
            with _theme_state_lock(state_dir):
                if _owns_claim(claim_path, claim):
                    claim_path.unlink()


def _owns_claim(path: Path, claim: os.stat_result) -> bool:
    try:
        return os.path.samestat(path.lstat(), claim)
    except FileNotFoundError:
        return False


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

    claim_path = state_dir / ".theme-apply-receipt.claim"
    with _claim_receipt(staged_path, claim_path) as (stream, claim):
        staged_doc = json.load(stream)
        if not isinstance(staged_doc, dict):
            raise RuntimeError("Staged theme receipt is not a JSON object")
        frontier = parse_frontier(sorted(set(frontier_fn(cache_dir, community_ids))))
        if frontier is None:
            raise RuntimeError("Cache inspector returned an invalid community frontier")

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

        with _gtk_sync_lock(state_dir):
            with _theme_state_lock(state_dir):
                if not _owns_claim(claim_path, claim) or os.path.lexists(staged_path):
                    raise RuntimeError("Theme receipt publication was superseded")

            # Run the terminal GTK appearance hook after GTK3/GTK4 leaves have rendered
            # and before publishing the receipt so consumers observe a coherent apply.
            sync_gtk_appearance(noctalia_bin, gtk_apply_script)

            with _theme_state_lock(state_dir):
                if not _owns_claim(claim_path, claim) or os.path.lexists(staged_path):
                    raise RuntimeError("Theme receipt publication was superseded")
                previous_receipt = read_valid_receipt(final_path, inspector_sha256)
                atomic_write_bytes(
                    final_path,
                    published_bytes,
                    prefix=f"{final_path.name}.nixconf-publish.",
                )

                # Carry forward bootstrap proof only when it directly certified the
                # immediately preceding receipt for this exact cache frontier. Any
                # frontier shift or uncertified status is invalidated so an A->B->A
                # rollback cannot regain PASS without a fresh bootstrap.
                status_loaded = read_json_regular_file(status_path)
                if status_loaded is None:
                    _unlink_regular_if_present(status_path)
                    return
                status_doc, _, _ = status_loaded
                if (
                    previous_receipt is not None
                    and previous_receipt.frontier == frontier
                    and bootstrap_status_is_valid(status_doc, inspector_sha256, frontier)
                    and status_doc.get("receipt_sha256") == previous_receipt.sha256
                ):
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
                else:
                    _unlink_regular_if_present(status_path)


def ensure_bat_config(config_home: Path) -> None:
    bat_config = config_home / "bat" / "config"
    ghostty_config = str(config_home / "ghostty" / "config")
    if "\n" in ghostty_config or "\r" in ghostty_config:
        print("Cannot represent multiline Ghostty path in Bat config", file=sys.stderr)
        return
    escaped = ghostty_config.replace("\\", "\\\\").replace('"', '\\"')
    bat_mapping = f'--map-syntax="{escaped}:Ghostty Config"'
    legacy_mappings = {
        f"--map-syntax={ghostty_config}:Ghostty Config",
        f"--map-syntax {ghostty_config}:Ghostty Config",
    }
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
    except OSError as exc:
        print(
            f"Bat config could not be initialized ({exc}); its community hook may be degraded",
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
    lines = existing.splitlines(keepends=True)
    updated = "".join(line for line in lines if line.rstrip("\r\n") not in legacy_mappings)
    if bat_mapping not in updated.splitlines():
        if updated and not updated.endswith("\n"):
            updated += "\n"
        updated += bat_mapping + "\n"
    if updated != existing:
        try:
            atomic_write_bytes(bat_config, updated.encode("utf-8"), prefix=".nixconf-bat.")
        except OSError as exc:
            print(
                f"Bat config could not be updated ({exc}); its community hook may be degraded",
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
    except OSError as exc:
        print(
            f"Fastfetch config could not be initialized ({exc}); only its community hook may be degraded",
            file=sys.stderr,
        )
    finally:
        if staged_name is not None:
            try:
                os.unlink(staged_name)
            except OSError:
                pass


def _publish_bootstrap_status(
    *,
    receipt_path: Path,
    bootstrap_status_path: Path,
    inspector_sha256: str,
    expected_frontier: list[str],
) -> tuple[str, list[str] | None]:
    try:
        with _theme_state_lock(bootstrap_status_path.parent):
            snapshot = read_valid_receipt(receipt_path, inspector_sha256)
            if snapshot is None or snapshot.frontier != expected_frontier:
                return ("receipt_mismatch", snapshot.frontier if snapshot else None)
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
        return ("io_error", None)
    return ("published", expected_frontier)


def publish_bootstrap_status(
    *,
    receipt_path: Path,
    bootstrap_status_path: Path,
    inspector_sha256: str,
    expected_frontier: list[str],
) -> bool:
    outcome, _ = _publish_bootstrap_status(
        receipt_path=receipt_path,
        bootstrap_status_path=bootstrap_status_path,
        inspector_sha256=inspector_sha256,
        expected_frontier=expected_frontier,
    )
    return outcome == "published"


def run_noctalia_apply(noctalia_bin: Path, timeout: float) -> None:
    subprocess.run(
        [str(noctalia_bin), "msg", "templates-apply"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=True,
        timeout=timeout,
    )


def run_bootstrap(
    *,
    config_home: Path,
    state_dir: Path,
    inspector_sha256: str,
    community_ids: Sequence[str],
    frontier_fn: Callable[[Path, Sequence[str]], list[str]],
    apply_fn: Callable[[float], None],
    sleep_fn: Callable[[float], None] = time.sleep,
    monotonic: Callable[[], float] = time.monotonic,
    timeout_seconds: float = 90,
) -> int:
    deadline = monotonic() + timeout_seconds
    ensure_bat_config(config_home)
    ensure_fastfetch_config(config_home)

    unique_ids = list(dict.fromkeys(community_ids))
    cache_dir = state_dir / "community-templates"
    receipt_path = state_dir / "theme-apply-receipt.json"
    bootstrap_status_path = state_dir / "theme-bootstrap-status.json"
    state = _BootstrapState.empty(len(unique_ids))

    while monotonic() < deadline:
        state.settle_pending_apply(receipt_path, inspector_sha256)
        state.observe_frontier(frontier_fn, cache_dir, unique_ids)
        state.reconcile_completions()

        if state.pending_apply is None and state.has_new_current_frontier:
            before = read_valid_receipt(receipt_path, inspector_sha256)
            remaining = deadline - monotonic()
            if remaining <= 0:
                break
            try:
                apply_fn(min(SUBPROCESS_TIMEOUT_SECONDS, remaining))
            except subprocess.TimeoutExpired:
                state.last_failure = "templates-apply timed out"
            except subprocess.CalledProcessError as exc:
                state.last_failure = f"templates-apply exited {exc.returncode}"
            except OSError as exc:
                state.last_failure = f"templates-apply failed ({exc.strerror or exc})"
            else:
                state.last_failure = "waiting for receipt"
                state.pending_apply = PendingApply(
                    before_receipt_identity=before.identity if before else "",
                    generations=state.current.copy(),
                )

        state.maybe_publish_status(
            receipt_path=receipt_path,
            bootstrap_status_path=bootstrap_status_path,
            inspector_sha256=inspector_sha256,
        )
        remaining = deadline - monotonic()
        if remaining > 0:
            sleep_fn(min(1.0, remaining))

    if state.pending_apply is not None:
        state.settle_pending_apply(receipt_path, inspector_sha256)
        state.maybe_publish_status(
            receipt_path=receipt_path,
            bootstrap_status_path=bootstrap_status_path,
            inspector_sha256=inspector_sha256,
        )

    if (
        len(state.current_frontier_list) != state.selected_count
        or state.pending_apply is not None
        or state.has_new_current_frontier
        or state.status_published_frontier != tuple(state.current_frontier_list)
    ):
        unready_count = state.selected_count - len(state.current_frontier_list)
        status_published = (
            state.status_published_frontier == tuple(state.current_frontier_list)
        )
        print(
            "Noctalia community template observation window ended: "
            f"ready={len(state.current_frontier_list)} unready={unready_count} "
            f"pending_apply={state.pending_apply is not None} "
            f"unapplied={state.has_new_current_frontier} "
            f"status_published={status_published}"
            + (f" last_error={state.last_failure}" if state.last_failure else ""),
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
    apply_cmd.add_argument("--timeout-seconds", type=_positive_int, default=90)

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
        apply_fn=lambda timeout: run_noctalia_apply(args.noctalia_bin, timeout),
        timeout_seconds=args.timeout_seconds,
    )


if __name__ == "__main__":
    raise SystemExit(main())
