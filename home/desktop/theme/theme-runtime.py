#!/usr/bin/env python3
"""Best-effort Noctalia community-theme bootstrap worker.

Prepares mutable Bat/Fastfetch roots expected by community hooks and works
around Noctalia v5.7.0's cold-cache deduplication (where asynchronous community
template downloads trigger a non-forced reload skipped by sameInputs) by
invoking `noctalia msg templates-apply` when missing template.toml files appear.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile
import time
from collections.abc import Sequence
from pathlib import Path

DEFAULT_POLL_INTERVAL = 0.5
APPLY_TIMEOUT_SECONDS = 15.0


def _atomic_write_bytes(target: Path, payload: bytes, prefix: str) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, staged_name = tempfile.mkstemp(prefix=prefix, dir=target.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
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


def ensure_bat_config(config_home: Path) -> bool:
    """Ensure mutable bat/config carries the Ghostty syntax mapping. Returns True if changed."""
    bat_config = config_home / "bat" / "config"
    ghostty_config = str(config_home / "ghostty" / "config")
    if "\n" in ghostty_config or "\r" in ghostty_config:
        print("Cannot represent multiline Ghostty path in Bat config", file=sys.stderr)
        return False

    escaped = ghostty_config.replace("\\", "\\\\").replace('"', '\\"')
    bat_mapping = f'--map-syntax="{escaped}:Ghostty Config"'
    legacy_mappings = {
        f"--map-syntax={ghostty_config}:Ghostty Config",
        f"--map-syntax {ghostty_config}:Ghostty Config",
    }

    created = False
    try:
        bat_config.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(bat_config, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        os.close(fd)
        created = True
    except FileExistsError:
        pass
    except OSError as exc:
        print(f"Bat config could not be initialized ({exc})", file=sys.stderr)
        return False

    if bat_config.is_symlink() or not bat_config.is_file():
        print("Bat config is not a mutable regular file; preserving untouched", file=sys.stderr)
        return False

    try:
        existing = bat_config.read_bytes().decode("utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        print(f"Bat config could not be read as UTF-8 ({exc}); preserving untouched", file=sys.stderr)
        return False

    lines = existing.splitlines(keepends=True)
    updated = "".join(line for line in lines if line.rstrip("\r\n") not in legacy_mappings)
    if bat_mapping not in updated.splitlines():
        if updated and not updated.endswith("\n"):
            updated += "\n"
        updated += bat_mapping + "\n"

    if updated != existing:
        try:
            _atomic_write_bytes(bat_config, updated.encode("utf-8"), prefix=".nixconf-bat.")
            return True
        except OSError as exc:
            print(f"Bat config could not be updated ({exc})", file=sys.stderr)
            return created
    return created


def ensure_fastfetch_config(config_home: Path) -> bool:
    """Atomically seed an empty JSON object for Fastfetch if absent. Returns True if created."""
    fastfetch_config = config_home / "fastfetch" / "config.jsonc"
    if fastfetch_config.is_symlink() or (fastfetch_config.exists() and not fastfetch_config.is_file()):
        print("Fastfetch config is not a mutable regular file; preserving untouched", file=sys.stderr)
        return False
    if fastfetch_config.exists():
        return False

    staged_name: str | None = None
    try:
        fastfetch_config.parent.mkdir(parents=True, exist_ok=True)
        fd, staged_name = tempfile.mkstemp(prefix=".nixconf-fastfetch.", dir=fastfetch_config.parent)
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write("{}\n")
        try:
            os.link(staged_name, fastfetch_config)
            return True
        except FileExistsError:
            return False
    except OSError as exc:
        print(f"Fastfetch config could not be initialized ({exc})", file=sys.stderr)
        return False
    finally:
        if staged_name is not None:
            try:
                os.unlink(staged_name)
            except OSError:
                pass


def cached_community_ids(state_dir: Path, community_ids: Sequence[str]) -> set[str]:
    templates_dir = state_dir / "community-templates"
    ready: set[str] = set()
    for template_id in community_ids:
        manifest = templates_dir / template_id / "template.toml"
        try:
            if not manifest.is_symlink() and manifest.is_file() and manifest.stat().st_size > 0:
                ready.add(template_id)
        except OSError:
            continue
    return ready


def run_noctalia_apply(noctalia_bin: Path, timeout: float = APPLY_TIMEOUT_SECONDS) -> bool:
    try:
        result = subprocess.run(
            [str(noctalia_bin), "msg", "templates-apply"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return False
    return result.returncode == 0


def run_bootstrap(
    *,
    config_home: Path,
    state_dir: Path,
    noctalia_bin: Path,
    community_ids: Sequence[str],
    timeout_seconds: float,
    poll_interval: float = DEFAULT_POLL_INTERVAL,
) -> int:
    roots_changed = ensure_bat_config(config_home)
    roots_changed = ensure_fastfetch_config(config_home) or roots_changed

    target_ids = set(community_ids)
    initial_ready = cached_community_ids(state_dir, community_ids)
    if not roots_changed and initial_ready == target_ids:
        return 0

    deadline = time.monotonic() + timeout_seconds
    applied_ids: set[str] = set() if roots_changed else set(initial_ready)
    needs_apply = roots_changed

    while True:
        current_ready = cached_community_ids(state_dir, community_ids)
        if current_ready - applied_ids:
            needs_apply = True

        if needs_apply and (current_ready or not target_ids):
            if run_noctalia_apply(noctalia_bin):
                applied_ids = set(current_ready)
                needs_apply = False

        if not needs_apply and applied_ids == target_ids:
            return 0

        remaining = deadline - time.monotonic()
        if remaining <= 0:
            missing = sorted(target_ids - applied_ids)
            if missing or needs_apply:
                print(
                    f"Community theme bootstrap timed out (unapplied: {', '.join(missing) or 'pending apply'})",
                    file=sys.stderr,
                )
            return 0

        time.sleep(min(poll_interval, remaining))


def parse_community_ids(raw: str) -> list[str]:
    return [item.strip() for item in raw.split(",") if item.strip()]


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Noctalia community-theme cold-cache bootstrap")
    parser.add_argument("--config-home", type=Path, required=True)
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--noctalia-bin", type=Path, required=True)
    parser.add_argument("--community-ids", required=True)
    parser.add_argument("--timeout-seconds", type=float, default=90.0)
    parser.add_argument("--poll-interval", type=float, default=DEFAULT_POLL_INTERVAL)
    args = parser.parse_args(argv)
    if args.timeout_seconds <= 0 or args.poll_interval <= 0:
        parser.error("timeout-seconds and poll-interval must be positive")
    return run_bootstrap(
        config_home=args.config_home,
        state_dir=args.state_dir,
        noctalia_bin=args.noctalia_bin,
        community_ids=parse_community_ids(args.community_ids),
        timeout_seconds=args.timeout_seconds,
        poll_interval=args.poll_interval,
    )


if __name__ == "__main__":
    raise SystemExit(main())
