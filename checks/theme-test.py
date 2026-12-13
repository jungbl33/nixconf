#!/usr/bin/env python3
"""Focused behavioral tests for the lightweight Noctalia community-theme worker."""

from __future__ import annotations

import importlib.util
import os
import stat
import tempfile
import threading
import time
import unittest
from pathlib import Path

RUNTIME_PATH = Path(os.environ["THEME_RUNTIME_SCRIPT"])
SHELL_PATH = os.environ["THEME_RUNTIME_SHELL"]

spec = importlib.util.spec_from_file_location("theme_runtime", RUNTIME_PATH)
assert spec is not None and spec.loader is not None
runtime = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runtime)


def write_stub_noctalia(directory: Path, log_path: Path, fail_first: int = 0) -> Path:
    counter = directory / "calls.count"
    stub = directory / "noctalia"
    stub.write_text(
        f"""#!{SHELL_PATH}
set -eu
count=0
if [ -f "{counter}" ]; then
  count="$(cat "{counter}")"
fi
count=$((count + 1))
printf '%s' "$count" > "{counter}"
printf '%s\\n' "$*" >> "{log_path}"
if [ "$count" -le {fail_first} ]; then
  exit 1
fi
exit 0
""",
        encoding="utf-8",
    )
    stub.chmod(0o755)
    return stub


class ThemeRuntimeTests(unittest.TestCase):
    def test_ensure_bat_config_adds_mapping_strips_legacy_and_is_idempotent(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp)
            bat_cfg = cfg / "bat" / "config"
            bat_cfg.parent.mkdir(parents=True)
            ghostty = str(cfg / "ghostty" / "config")
            bat_cfg.write_text(
                f'--theme="Noctalia"\n--map-syntax={ghostty}:Ghostty Config\n',
                encoding="utf-8",
            )

            self.assertTrue(runtime.ensure_bat_config(cfg))
            content = bat_cfg.read_text(encoding="utf-8").splitlines()
            self.assertEqual(
                content,
                ['--theme="Noctalia"', f'--map-syntax="{ghostty}:Ghostty Config"'],
            )
            # Second call is a no-op.
            self.assertFalse(runtime.ensure_bat_config(cfg))

    def test_ensure_fastfetch_config_seeds_once_and_preserves_existing_or_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp)
            ff = cfg / "fastfetch" / "config.jsonc"
            self.assertTrue(runtime.ensure_fastfetch_config(cfg))
            self.assertEqual(ff.read_text(encoding="utf-8"), "{}\n")
            self.assertFalse(runtime.ensure_fastfetch_config(cfg))

            # Symlink is left untouched without failing.
            ff.unlink()
            outside = cfg / "outside.jsonc"
            outside.write_text('{"keep": true}\n', encoding="utf-8")
            ff.symlink_to(outside)
            self.assertFalse(runtime.ensure_fastfetch_config(cfg))
            self.assertTrue(ff.is_symlink())
            self.assertEqual(outside.read_text(encoding="utf-8"), '{"keep": true}\n')

    def test_warm_cache_with_initialized_roots_skips_ipc(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg = root / "config"
            state = root / "state" / "noctalia"
            log = root / "ipc.log"
            stub = write_stub_noctalia(root, log)

            # Pre-seed roots and state cache.
            runtime.ensure_bat_config(cfg)
            runtime.ensure_fastfetch_config(cfg)
            for tid in ("bat", "zed"):
                manifest = state / "community-templates" / tid / "template.toml"
                manifest.parent.mkdir(parents=True, exist_ok=True)
                manifest.write_text("[templates.x]\n", encoding="utf-8")

            rc = runtime.run_bootstrap(
                config_home=cfg,
                state_dir=state,
                noctalia_bin=stub,
                community_ids=["bat", "zed"],
                timeout_seconds=2.0,
                poll_interval=0.02,
            )
            self.assertEqual(rc, 0)
            self.assertFalse(log.exists())

    def test_cold_cache_applies_incrementally_and_retries_ipc(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg = root / "config"
            state = root / "state" / "noctalia"
            log = root / "ipc.log"
            stub = write_stub_noctalia(root, log, fail_first=1)

            def materialize() -> None:
                time.sleep(0.05)
                m1 = state / "community-templates" / "bat" / "template.toml"
                m1.parent.mkdir(parents=True, exist_ok=True)
                m1.write_text("[templates.bat]\n", encoding="utf-8")
                time.sleep(0.1)
                m2 = state / "community-templates" / "zed" / "template.toml"
                m2.parent.mkdir(parents=True, exist_ok=True)
                m2.write_text("[templates.zed]\n", encoding="utf-8")

            worker = threading.Thread(target=materialize, daemon=True)
            worker.start()
            rc = runtime.run_bootstrap(
                config_home=cfg,
                state_dir=state,
                noctalia_bin=stub,
                community_ids=["bat", "zed"],
                timeout_seconds=2.0,
                poll_interval=0.02,
            )
            worker.join(timeout=2.0)

            self.assertEqual(rc, 0)
            calls = log.read_text(encoding="utf-8").splitlines()
            # At least one failed initial IPC attempt + successful apply after both arrive.
            self.assertGreaterEqual(len(calls), 2)
            self.assertTrue(all(line == "msg templates-apply" for line in calls))

    def test_cold_cache_ignores_symlinks_and_exits_zero_on_timeout(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg = root / "config"
            state = root / "state" / "noctalia"
            log = root / "ipc.log"
            stub = write_stub_noctalia(root, log)

            outside = root / "real.toml"
            outside.write_text("[templates.bat]\n", encoding="utf-8")
            bad = state / "community-templates" / "bat" / "template.toml"
            bad.parent.mkdir(parents=True, exist_ok=True)
            bad.symlink_to(outside)

            rc = runtime.run_bootstrap(
                config_home=cfg,
                state_dir=state,
                noctalia_bin=stub,
                community_ids=["bat"],
                timeout_seconds=0.08,
                poll_interval=0.02,
            )
            self.assertEqual(rc, 0)
            self.assertFalse(log.exists())


if __name__ == "__main__":
    unittest.main()
