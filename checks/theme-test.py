from __future__ import annotations

import argparse
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock


THEME_TEXT = ":root { --fixture: {{ colors.primary.default.hex }}; }\n"
HOOK_TEXT = "#!/bin/sh\nexit 0\n"
VALID_MANIFEST = """\
[catalog.fixture]
name = "Fixture"
category = "test"

[templates.fixture]
input_path = "theme.css"
output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
post_hook = "bash '{{ config_dir }}/apply.sh'"
"""


def _md5_hex(text: str) -> str:
    return hashlib.md5(text.encode("utf-8"), usedforsecurity=False).hexdigest()


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load module from {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def _valid_palette() -> dict[str, str]:
    return {
        "primary": "#112233",
        "on_primary": "#223344",
        "background": "#334455",
        "on_background": "#445566",
        "surface": "#556677",
        "on_surface": "#667788",
        "error": "#778899",
    }


def _make_receipt_payload(
    *,
    inspector_sha256: str,
    frontier: list[str],
    mode: str = "dark",
) -> dict[str, object]:
    return {
        "schema": 1,
        "mode": mode,
        "palette": _valid_palette(),
        "frontier": frontier,
        "inspector_sha256": inspector_sha256,
    }


class ThemeReceiptHookTests(unittest.TestCase):
    def setUp(self) -> None:
        self.hook_exe = Path(os.environ["THEME_RECEIPT_HOOK"])
        self.receipt_template = Path(os.environ["THEME_RECEIPT_TEMPLATE"])
        self.inspector_path = Path(os.environ["THEME_COMMUNITY_INSPECTOR"])
        self.adw_share = os.environ["THEME_ADW_SHARE"]
        self.runtime_shell = os.environ["THEME_RUNTIME_SHELL"]
        self.inspector_sha256 = hashlib.sha256(
            self.inspector_path.read_bytes()
        ).hexdigest()

    def _render_receipt_template(self, mode: str) -> str:
        rendered = self.receipt_template.read_text(encoding="utf-8")
        rendered = rendered.replace("{{ mode }}", mode)
        for key, value in _valid_palette().items():
            rendered = rendered.replace(f"{{{{colors.{key}.default.hex}}}}", value)
        self.assertNotIn("{{", rendered)
        return rendered

    def _prepare_fixture(self, root: Path, *, mode: str = "dark") -> dict[str, Path]:
        state_home = root / "state"
        config_home = root / "config"
        noctalia_state = state_home / "noctalia"
        cache_dir = noctalia_state / "community-templates"
        bin_dir = root / "bin"
        for directory in (
            cache_dir,
            bin_dir,
            config_home / "gtk-3.0",
            config_home / "gtk-4.0",
        ):
            directory.mkdir(parents=True, mode=0o700)

        for gtk_dir in (config_home / "gtk-3.0", config_home / "gtk-4.0"):
            (gtk_dir / "gtk.css").write_text("", encoding="utf-8")
            (gtk_dir / "noctalia.css").write_text("/* palette */\n", encoding="utf-8")

        stub_noctalia = bin_dir / "noctalia"
        stub_noctalia.write_text(
            f"#!{self.runtime_shell}\n"
            '[ "$*" = "msg theme-mode-get" ] || exit 1\n'
            'printf "%s\\n" "$RESOLVED_MODE"\n',
            encoding="utf-8",
        )
        os.chmod(stub_noctalia, 0o700)

        staged = noctalia_state / "theme-apply-receipt.json.next"
        staged.write_text(self._render_receipt_template(mode), encoding="utf-8")
        return {
            "state_home": state_home,
            "config_home": config_home,
            "staged": staged,
            "final": noctalia_state / "theme-apply-receipt.json",
            "status": noctalia_state / "theme-bootstrap-status.json",
            "stub_noctalia": stub_noctalia,
        }

    def _run_hook(self, paths: dict[str, Path], resolved_mode: str = "dark") -> None:
        env = os.environ.copy()
        env["XDG_CONFIG_HOME"] = str(paths["config_home"])
        env["XDG_STATE_HOME"] = str(paths["state_home"])
        env["XDG_DATA_DIRS"] = self.adw_share
        # Keep the real hook's GTK selection private to this fixture.
        env["GSETTINGS_BACKEND"] = "keyfile"
        env["RESOLVED_MODE"] = resolved_mode
        subprocess.run(
            [self.hook_exe, "--noctalia-bin", paths["stub_noctalia"]],
            check=True,
            env=env,
        )
        selected = subprocess.check_output(
            [os.environ["THEME_GSETTINGS"], "get", "org.gnome.desktop.interface", "gtk-theme"],
            env=env, text=True,
        )
        theme = "adw-gtk3-dark" if resolved_mode == "dark" else "adw-gtk3"
        self.assertEqual(shlex.split(selected), [theme])

    def test_publishes_receipt_syncs_gtk_and_updates_matching_bootstrap_status(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory(prefix="theme-receipt-test-") as tmp:
            paths = self._prepare_fixture(Path(tmp), mode="dark")
            previous_bytes = (
                json.dumps(
                    _make_receipt_payload(
                        inspector_sha256=self.inspector_sha256,
                        frontier=[],
                        mode="light",
                    ),
                    indent=2,
                )
                + "\n"
            ).encode("utf-8")
            paths["final"].write_bytes(previous_bytes)
            previous_sha = hashlib.sha256(previous_bytes).hexdigest()
            paths["status"].write_text(
                json.dumps(
                    {
                        "schema": 1,
                        "inspector_sha256": self.inspector_sha256,
                        "receipt_sha256": previous_sha,
                        "frontier": [],
                    }
                ),
                encoding="utf-8",
            )

            # The live mode can change after the receipt was rendered.
            self._run_hook(paths, resolved_mode="light")

            self.assertFalse(paths["staged"].exists())
            published = json.loads(paths["final"].read_text(encoding="utf-8"))
            self.assertEqual(published["schema"], 1)
            self.assertEqual(published["mode"], "dark")
            self.assertEqual(published["inspector_sha256"], self.inspector_sha256)
            self.assertEqual(published["frontier"], [])

            expected_receipt_sha = hashlib.sha256(
                paths["final"].read_bytes()
            ).hexdigest()
            updated_status = json.loads(paths["status"].read_text(encoding="utf-8"))
            self.assertEqual(updated_status["receipt_sha256"], expected_receipt_sha)

            for gtk_dir in ("gtk-3.0", "gtk-4.0"):
                css_text = (paths["config_home"] / gtk_dir / "gtk.css").read_text(
                    encoding="utf-8"
                )
                self.assertRegex(
                    re.sub(r"/\*.*?\*/", "", css_text, flags=re.DOTALL),
                    r"""(?m)^\s*@import\s+(?:url\(\s*(["']?)noctalia\.css\1\s*\)|(["'])noctalia\.css\2)\s*;""",
                    gtk_dir,
                )

    def test_frontier_change_and_rollback_cannot_revive_bootstrap_status(self) -> None:
        with tempfile.TemporaryDirectory(prefix="theme-receipt-stale-") as tmp:
            paths = self._prepare_fixture(Path(tmp), mode="dark")
            frontier_a = [f"bat:{'a' * 64}"]
            receipt_a_bytes = (
                json.dumps(
                    _make_receipt_payload(
                        inspector_sha256=self.inspector_sha256,
                        frontier=frontier_a,
                        mode="dark",
                    ),
                    indent=2,
                )
                + "\n"
            ).encode("utf-8")
            paths["final"].write_bytes(receipt_a_bytes)
            status_a = json.dumps(
                {
                    "schema": 1,
                    "inspector_sha256": self.inspector_sha256,
                    "receipt_sha256": hashlib.sha256(receipt_a_bytes).hexdigest(),
                    "frontier": frontier_a,
                }
            )
            paths["status"].write_text(status_a, encoding="utf-8")

            # Frontier shifts from A to empty (B): stale status must be invalidated.
            self._run_hook(paths, resolved_mode="dark")
            published_empty = json.loads(paths["final"].read_text(encoding="utf-8"))
            self.assertEqual(published_empty["frontier"], [])
            self.assertFalse(paths["status"].exists())

            # Even if an old status matching frontier [] with an unrelated digest is
            # present on disk, publishing without a certified preceding receipt cannot
            # re-certify PASS.
            paths["staged"].write_text(self._render_receipt_template("light"), encoding="utf-8")
            paths["status"].write_text(
                json.dumps(
                    {
                        "schema": 1,
                        "inspector_sha256": self.inspector_sha256,
                        "receipt_sha256": "0" * 64,
                        "frontier": [],
                    }
                ),
                encoding="utf-8",
            )
            self._run_hook(paths, resolved_mode="light")
            self.assertFalse(paths["status"].exists())


class FakeClock:
    def __init__(self):
        self.now = 0.0

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


class ApplyCommunityThemesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.runtime = _load_module(
            "nixconf_theme_runtime_under_test",
            Path(os.environ["THEME_RUNTIME_SCRIPT"]),
        )

    def assert_bat_settings(self, config_home, *, style=None):
        text = (config_home / "bat" / "config").read_text()
        options = argparse.ArgumentParser()
        options.add_argument("--map-syntax", action="append")
        options.add_argument("--style")
        args = options.parse_args(shlex.split(text, comments=True))
        self.assertEqual(args.map_syntax, [f"{config_home / 'ghostty' / 'config'}:Ghostty Config"])
        self.assertEqual(args.style, style)

    def test_ensure_bat_config_idempotent_and_private(self) -> None:
        with tempfile.TemporaryDirectory(prefix="theme-bat-init-") as tmp:
            config_home = Path(tmp) / "config"
            self.runtime.ensure_bat_config(config_home)
            self.runtime.ensure_bat_config(config_home)
            bat_config = config_home / "bat" / "config"
            self.assert_bat_settings(config_home)
            self.assertEqual(stat.S_IMODE(bat_config.stat().st_mode), 0o600)

    def test_real_bat_reads_only_the_requested_file_after_migration(self):
        with tempfile.TemporaryDirectory(prefix="theme-bat-") as tmp:
            root = Path(tmp)
            config_home = root / 'my "config"'
            bat_config = config_home / "bat" / "config"
            bat_config.parent.mkdir(parents=True)
            ghostty = config_home / "ghostty" / "config"
            other = root / "unrelated.txt"
            other.write_text("only this file\n")
            for separator in ("=", " "):
                with self.subTest(separator=separator):
                    bat_config.write_text(
                        f"# custom\n--map-syntax{separator}{ghostty}:Ghostty Config\n--style=plain"
                    )
                    self.runtime.ensure_bat_config(config_home)
                    self.runtime.ensure_bat_config(config_home)
                    self.assertIn("# custom", bat_config.read_text().splitlines())
                    self.assert_bat_settings(config_home, style="plain")
                    result = subprocess.run(
                        [os.environ["THEME_BAT"], "--paging=never", str(other)],
                        env=dict(os.environ, BAT_CONFIG_PATH=str(bat_config)),
                        capture_output=True, text=True, cwd=root,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout, "only this file\n")

    def test_ensure_fastfetch_config_creates_and_preserves_existing(self) -> None:
        with tempfile.TemporaryDirectory(prefix="theme-fastfetch-init-") as tmp:
            config_home = Path(tmp) / "config"
            self.runtime.ensure_fastfetch_config(config_home)
            fastfetch_config = config_home / "fastfetch" / "config.jsonc"
            self.assertEqual(json.loads(fastfetch_config.read_text(encoding="utf-8")), {})

            fastfetch_config.write_text('{"custom": true}\n', encoding="utf-8")
            self.runtime.ensure_fastfetch_config(config_home)
            self.assertEqual(
                fastfetch_config.read_text(encoding="utf-8"),
                '{"custom": true}\n',
            )

    def test_ensure_configs_skip_symlinks(self) -> None:
        with tempfile.TemporaryDirectory(prefix="theme-symlink-init-") as tmp:
            symlink_home = Path(tmp) / "symlink-config"
            (symlink_home / "bat").mkdir(parents=True)
            (symlink_home / "fastfetch").mkdir(parents=True)
            (symlink_home / "bat" / "config").symlink_to("/nonexistent/bat")
            (symlink_home / "fastfetch" / "config.jsonc").symlink_to(
                "/nonexistent/fastfetch"
            )
            self.runtime.ensure_bat_config(symlink_home)
            self.runtime.ensure_fastfetch_config(symlink_home)
            self.assertTrue((symlink_home / "bat" / "config").is_symlink())
            self.assertTrue((symlink_home / "fastfetch" / "config.jsonc").is_symlink())

    def test_ensure_bat_config_preserves_invalid_utf8(self) -> None:
        with tempfile.TemporaryDirectory(prefix="theme-utf8-init-") as tmp:
            invalid_utf8_home = Path(tmp) / "invalid-utf8-config"
            (invalid_utf8_home / "bat").mkdir(parents=True)
            (invalid_utf8_home / "bat" / "config").write_bytes(b"\xff\xfe")
            self.runtime.ensure_bat_config(invalid_utf8_home)
            self.assertEqual(
                (invalid_utf8_home / "bat" / "config").read_bytes(),
                b"\xff\xfe",
            )

    def test_ensure_fastfetch_config_tolerates_unwritable_parent(self) -> None:
        with tempfile.TemporaryDirectory(prefix="theme-fastfetch-ro-") as tmp:
            config_home = Path(tmp) / "config"
            fastfetch_dir = config_home / "fastfetch"
            fastfetch_dir.mkdir(parents=True)
            fastfetch_dir.chmod(0o500)
            try:
                self.runtime.ensure_fastfetch_config(config_home)
                self.assertFalse((fastfetch_dir / "config.jsonc").exists())
            finally:
                fastfetch_dir.chmod(0o700)

    def test_bootstrap_advances_receipt_tolerates_single_miss_and_prunes_after_two(
        self,
    ) -> None:
        inspector_sha = "1" * 64
        bat_entry = f"bat:{'a' * 64}"
        zed_entry = f"zed:{'b' * 64}"
        frontiers = [
            [bat_entry],
            [bat_entry, zed_entry],
            [bat_entry, zed_entry],
            [bat_entry],
            [bat_entry, zed_entry],
            [bat_entry],
            [bat_entry],
            [bat_entry, zed_entry],
            [bat_entry, zed_entry],
        ]

        with tempfile.TemporaryDirectory(prefix="theme-bootstrap-test-") as tmp:
            root = Path(tmp)
            config_home = root / "config"
            state_dir = root / "state" / "noctalia"
            state_dir.mkdir(parents=True)
            receipt_path = state_dir / "theme-apply-receipt.json"
            status_path = state_dir / "theme-bootstrap-status.json"

            tick = {"index": 0}
            apply_calls: list[list[str]] = []
            receipt_hashes: list[str] = []

            def frontier_fn(_cache_dir: Path, _ids: list[str]) -> list[str]:
                return list(frontiers[tick["index"]])

            def apply_fn(_timeout: float) -> None:
                snapshot = list(frontiers[tick["index"]])
                apply_calls.append(snapshot)
                # On the first Bat-only request, publish a receipt that already includes Zed;
                # request/receipt intersection must NOT mark Zed completed without requesting it.
                receipt_frontier = (
                    [bat_entry, zed_entry] if len(apply_calls) == 1 else snapshot
                )
                payload = _make_receipt_payload(
                    inspector_sha256=inspector_sha,
                    frontier=receipt_frontier,
                    mode="light" if len(apply_calls) == 2 else "dark",
                )
                encoded = (json.dumps(payload, indent=2) + "\n").encode("utf-8")
                receipt_hashes.append(hashlib.sha256(encoded).hexdigest())
                staged = state_dir / f"receipt-test-{len(apply_calls)}.tmp"
                staged.write_bytes(encoded)
                os.replace(staged, receipt_path)

            def sleep_fn(_seconds: float) -> None:
                tick["index"] += 1

            exit_code = self.runtime.run_bootstrap(
                config_home=config_home,
                state_dir=state_dir,
                inspector_sha256=inspector_sha,
                community_ids=["bat", "zed"],
                frontier_fn=frontier_fn,
                apply_fn=apply_fn,
                sleep_fn=sleep_fn,
                monotonic=lambda: tick["index"],
                timeout_seconds=len(frontiers),
            )

            self.assertEqual(exit_code, 0)
            self.assertEqual(
                apply_calls,
                [
                    [bat_entry],
                    [bat_entry, zed_entry],
                    [bat_entry, zed_entry],
                ],
            )
            status_doc = json.loads(status_path.read_text(encoding="utf-8"))
            self.assertEqual(status_doc["schema"], 1)
            self.assertEqual(status_doc["inspector_sha256"], inspector_sha)
            self.assertEqual(status_doc["frontier"], [bat_entry, zed_entry])
            self.assertEqual(status_doc["receipt_sha256"], receipt_hashes[2])
            self.assertEqual(
                status_doc["receipt_sha256"],
                hashlib.sha256(receipt_path.read_bytes()).hexdigest(),
            )

    def test_bootstrap_expires_stalled_pending_apply_and_retries(self) -> None:
        inspector_sha = "1" * 64
        bat_entry = f"bat:{'a' * 64}"
        with tempfile.TemporaryDirectory(prefix="theme-bootstrap-retry-") as tmp:
            root = Path(tmp)
            config_home = root / "config"
            state_dir = root / "state" / "noctalia"
            state_dir.mkdir(parents=True)
            receipt_path = state_dir / "theme-apply-receipt.json"
            status_path = state_dir / "theme-bootstrap-status.json"

            calls: list[float] = []

            def apply_fn(_timeout: float) -> None:
                calls.append(clock.now)
                if len(calls) == 1:
                    # Simulate a deduplicated/dropped first apply that never updates the receipt.
                    return
                payload = _make_receipt_payload(
                    inspector_sha256=inspector_sha,
                    frontier=[bat_entry],
                )
                staged = state_dir / f"receipt-retry-{len(calls)}.tmp"
                staged.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
                os.replace(staged, receipt_path)

            clock = FakeClock()
            exit_code = self.runtime.run_bootstrap(
                config_home=config_home,
                state_dir=state_dir,
                inspector_sha256=inspector_sha,
                community_ids=["bat"],
                frontier_fn=lambda _cache, _ids: [bat_entry],
                apply_fn=apply_fn,
                sleep_fn=clock.sleep,
                monotonic=clock.monotonic,
                timeout_seconds=20,
            )
            self.assertEqual(exit_code, 0)
            self.assertEqual(len(calls), 2)
            self.assertEqual(calls[0], 0.0)
            self.assertGreaterEqual(calls[1], 5.0)
            self.assertLess(calls[1], 20.0)
            status_doc = json.loads(status_path.read_text(encoding="utf-8"))
            self.assertEqual(status_doc["frontier"], [bat_entry])

    def test_same_id_replacement_invalidates_completion_even_on_fast_rollback(self):
        a, b = "bat:" + "a" * 64, "bat:" + "b" * 64
        # Exercise both fast-rollback invariants:
        # 1) Ticks 0..2: tick 0 delays `a`'s receipt while tick 1 observes `b` and
        #    tick 2 rolls back to `a`; pending_apply invalidation rejects the late receipt.
        # 2) Ticks 3..6: once `a` settles into completed, tick 4 observes `b` whose
        #    apply fails and tick 5 rolls back to `a`; completed invalidation must not
        #    defer replacement like a 1-tick absence, so tick 5 must re-apply `a`.
        samples = [a, b, a, a, b, a, a]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clock = FakeClock()
            applied: list[str] = []
            pending_deliveries: list[tuple[int, list[str]]] = []
            receipt_seq = 0

            def write_receipt(frontier_items: list[str]) -> None:
                nonlocal receipt_seq
                receipt_seq += 1
                payload = _make_receipt_payload(
                    inspector_sha256="1" * 64,
                    frontier=frontier_items,
                    mode="light" if receipt_seq % 2 else "dark",
                )
                self.runtime.atomic_write_bytes(
                    root / "theme-apply-receipt.json",
                    (json.dumps(payload, indent=2) + "\n").encode("utf-8"),
                    "receipt.",
                )

            def frontier(_cache, _ids):
                now = int(clock.now)
                due = [item for item in pending_deliveries if item[0] <= now]
                pending_deliveries[:] = [item for item in pending_deliveries if item[0] > now]
                for _, items in due:
                    write_receipt(items)
                return [samples[now]]

            def apply(_timeout):
                now = int(clock.now)
                entry = samples[now]
                applied.append(entry)
                if len(applied) == 1:
                    # Deliver the first `a` receipt two ticks late (after `b` appeared).
                    pending_deliveries.append((now + 2, [a]))
                elif len(applied) == 4:
                    # Leave replacement `b` unsettled before the tick-5 rollback to `a`.
                    raise subprocess.CalledProcessError(1, ["noctalia"])
                else:
                    write_receipt([entry])

            self.runtime.run_bootstrap(
                config_home=root / "config",
                state_dir=root,
                inspector_sha256="1" * 64,
                community_ids=["bat"],
                frontier_fn=frontier,
                apply_fn=apply,
                sleep_fn=clock.sleep,
                monotonic=clock.monotonic,
                timeout_seconds=len(samples),
            )
            self.assertEqual(applied, [a, b, a, b, a])
            status = json.loads((root / "theme-bootstrap-status.json").read_text())
            self.assertEqual(status["frontier"], [a])

    def test_bootstrap_reapplies_when_receipt_frontier_lags_request_generation(self) -> None:
        a, b = "bat:" + "a" * 64, "bat:" + "b" * 64
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clock = FakeClock()
            applies = 0

            def apply(_timeout: float) -> None:
                nonlocal applies
                applies += 1
                # First apply publishes a receipt stamped with stale frontier `a`
                # even though `b` was current when requested; intersection must
                # reject completion and trigger a second apply.
                receipt_frontier = [a] if applies == 1 else [b]
                payload = _make_receipt_payload(
                    inspector_sha256="1" * 64,
                    frontier=receipt_frontier,
                    mode="light" if applies == 1 else "dark",
                )
                self.runtime.atomic_write_bytes(
                    root / "theme-apply-receipt.json",
                    (json.dumps(payload, indent=2) + "\n").encode("utf-8"),
                    "receipt.",
                )

            # Two ticks: tick 0 requests `b` and writes stale receipt `a`; tick 1 settles
            # stale receipt without completing `b`, so a second apply must run on tick 1
            # (too short for later status-drift recovery to mask incorrect completion).
            self.runtime.run_bootstrap(
                config_home=root / "config",
                state_dir=root,
                inspector_sha256="1" * 64,
                community_ids=["bat"],
                frontier_fn=lambda *_: [b],
                apply_fn=apply,
                sleep_fn=clock.sleep,
                monotonic=clock.monotonic,
                timeout_seconds=2,
            )
            self.assertEqual(applies, 2)
            status = json.loads((root / "theme-bootstrap-status.json").read_text())
            self.assertEqual(status["frontier"], [b])

    def test_bootstrap_caps_apply_and_sleep_to_the_monotonic_deadline(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clock = FakeClock()
            attempts = 0
            errors = io.StringIO()

            def slow_apply(command, **kwargs):
                nonlocal attempts
                attempts += 1
                self.assertEqual(command, ["noctalia", "msg", "templates-apply"])
                timeout = kwargs["timeout"]
                self.assertGreater(timeout, 0)
                self.assertLessEqual(timeout, 15.0)
                self.assertLessEqual(timeout, 90.0 - clock.now)
                clock.now += timeout - min(0.25, timeout / 2)
                raise subprocess.CalledProcessError(7, command)

            with mock.patch.object(subprocess, "run", slow_apply), contextlib.redirect_stderr(errors):
                self.runtime.run_bootstrap(
                    config_home=root / "config", state_dir=root, inspector_sha256="1" * 64,
                    community_ids=["bat"], frontier_fn=lambda *_: ["bat:" + "a" * 64],
                    apply_fn=lambda timeout: self.runtime.run_noctalia_apply(Path("noctalia"), timeout),
                    sleep_fn=clock.sleep, monotonic=clock.monotonic,
                )
            self.assertEqual(clock.now, 90.0)
            self.assertGreater(attempts, 1)
            self.assertIn("templates-apply exited 7", errors.getvalue())

    def test_staged_input_supersedes_inflight_gtk_sync(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            staged = root / "theme-apply-receipt.json.next"
            final = root / "theme-apply-receipt.json"
            dark = {"schema": 1, "mode": "dark", "palette": _valid_palette()}
            light = dict(dark, mode="light")
            staged.write_text(json.dumps(dark))

            def publish() -> None:
                self.runtime.publish_receipt(
                    state_dir=root,
                    noctalia_bin=Path("noctalia"),
                    gtk_apply_script=Path("gtk"),
                    inspector_sha256="a" * 64,
                    community_ids=[],
                    frontier_fn=lambda *_: [],
                )

            def supersede_with_staged(*_args) -> None:
                staged.write_text(json.dumps(light))

            with mock.patch.object(self.runtime, "sync_gtk_appearance", supersede_with_staged):
                with self.assertRaisesRegex(RuntimeError, "superseded"):
                    publish()
            self.assertFalse(final.exists())
            self.assertEqual(json.loads(staged.read_text()), light)

            with mock.patch.object(self.runtime, "sync_gtk_appearance"):
                publish()
            self.assertEqual(json.loads(final.read_text())["mode"], "light")
            self.assertFalse(staged.exists())

    def test_overlapping_publishers_serialize_gtk_writes_to_match_final_receipt(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            staged = root / "theme-apply-receipt.json.next"
            final = root / "theme-apply-receipt.json"
            dark = {"schema": 1, "mode": "dark", "palette": _valid_palette()}
            light = dict(dark, mode="light")
            staged.write_text(json.dumps(dark))

            gtk_writes: list[str] = []
            dark_in_gtk = threading.Event()
            light_wrote_staged = threading.Event()
            light_error: list[BaseException] = []
            gtk_guard = threading.Lock()
            active_gtk = 0
            overlap_detected = False

            def fake_sync(noctalia: Path, _script: Path) -> None:
                nonlocal active_gtk, overlap_detected
                mode_label = noctalia.name
                with gtk_guard:
                    if active_gtk > 0:
                        overlap_detected = True
                    active_gtk += 1
                try:
                    if mode_label == "dark":
                        dark_in_gtk.set()
                        self.assertTrue(
                            light_wrote_staged.wait(timeout=5.0),
                            "light did not write staged receipt in time",
                        )
                        # Wait until light claims staged (observed via staged disappearing),
                        # then hold briefly so an unlocked publisher would overlap inside fake_sync.
                        deadline = time.monotonic() + 5.0
                        while staged.exists() and time.monotonic() < deadline:
                            time.sleep(0.005)
                        self.assertFalse(staged.exists(), "light did not claim staged receipt in time")
                        time.sleep(0.05)
                    gtk_writes.append(mode_label)
                finally:
                    with gtk_guard:
                        active_gtk -= 1

            def run_publish(mode_label: str) -> None:
                self.runtime.publish_receipt(
                    state_dir=root,
                    noctalia_bin=Path(mode_label),
                    gtk_apply_script=Path("gtk"),
                    inspector_sha256="a" * 64,
                    community_ids=[],
                    frontier_fn=lambda *_: [],
                )

            def light_worker() -> None:
                try:
                    self.assertTrue(dark_in_gtk.wait(timeout=5.0), "dark did not enter GTK sync")
                    staged.write_text(json.dumps(light))
                    light_wrote_staged.set()
                    run_publish("light")
                except BaseException as exc:
                    light_error.append(exc)
                    light_wrote_staged.set()

            with mock.patch.object(self.runtime, "sync_gtk_appearance", fake_sync):
                worker = threading.Thread(target=light_worker)
                worker.start()
                try:
                    with self.assertRaisesRegex(RuntimeError, "superseded"):
                        run_publish("dark")
                finally:
                    worker.join(timeout=5.0)

            self.assertFalse(worker.is_alive())
            self.assertEqual(light_error, [])
            self.assertFalse(overlap_detected, "overlapping GTK sync ran concurrently")
            self.assertEqual(gtk_writes, ["dark", "light"])
            self.assertEqual(json.loads(final.read_text())["mode"], "light")
            self.assertFalse(staged.exists())

    def test_bootstrap_reapplies_after_receipt_drift_before_status_publish(self) -> None:
        inspector_sha = "1" * 64
        bat_entry = f"bat:{'a' * 64}"
        zed_entry = f"zed:{'b' * 64}"
        full_frontier = [bat_entry, zed_entry]
        with tempfile.TemporaryDirectory(prefix="theme-bootstrap-drift-") as tmp:
            config_home = Path(tmp) / "config"
            state_dir = Path(tmp) / "state" / "noctalia"
            state_dir.mkdir(parents=True)
            receipt_path = state_dir / "theme-apply-receipt.json"
            status_path = state_dir / "theme-bootstrap-status.json"

            now = [0.0]
            applies = [0]
            drifted_once = [False]

            def frontier_fn(_cache: Path, _ids: list[str]) -> list[str]:
                if applies[0] == 1 and not drifted_once[0]:
                    drifted_once[0] = True
                    # Simulate a concurrent receipt rewrite shrinking the frontier right
                    # between settle_pending_apply and publish_bootstrap_status.
                    receipt_path.write_text(
                        json.dumps(
                            _make_receipt_payload(
                                inspector_sha256=inspector_sha,
                                frontier=[bat_entry],
                                mode="light",
                            )
                        ),
                        encoding="utf-8",
                    )
                return list(full_frontier)

            def apply_fn(_timeout: float) -> None:
                applies[0] += 1
                receipt_path.write_text(
                    json.dumps(
                        _make_receipt_payload(
                            inspector_sha256=inspector_sha,
                            frontier=full_frontier,
                            mode="dark" if applies[0] == 1 else "light",
                        )
                    ),
                    encoding="utf-8",
                )

            with contextlib.redirect_stderr(io.StringIO()) as errors:
                rc = self.runtime.run_bootstrap(
                    config_home=config_home,
                    state_dir=state_dir,
                    inspector_sha256=inspector_sha,
                    community_ids=["bat", "zed"],
                    frontier_fn=frontier_fn,
                    apply_fn=apply_fn,
                    sleep_fn=lambda s: now.__setitem__(0, now[0] + s),
                    monotonic=lambda: now[0],
                    timeout_seconds=6.0,
                )

            self.assertEqual(rc, 0)
            self.assertEqual(applies[0], 2)
            self.assertEqual(json.loads(status_path.read_text())["frontier"], full_frontier)
            self.assertEqual(errors.getvalue(), "")

    def test_bootstrap_warns_when_status_never_published(self) -> None:
        inspector_sha = "1" * 64
        bat_entry = f"bat:{'a' * 64}"
        with tempfile.TemporaryDirectory(prefix="theme-bootstrap-unpub-") as tmp:
            config_home = Path(tmp) / "config"
            state_dir = Path(tmp) / "state" / "noctalia"
            state_dir.mkdir(parents=True)
            receipt_path = state_dir / "theme-apply-receipt.json"
            # Block theme-bootstrap-status.json with a directory so publish hits OSError.
            status = state_dir / "theme-bootstrap-status.json"
            status.mkdir()
            now = [0.0]

            def apply_fn(_timeout: float) -> None:
                receipt_path.write_text(
                    json.dumps(
                        _make_receipt_payload(
                            inspector_sha256=inspector_sha,
                            frontier=[bat_entry],
                        )
                    ),
                    encoding="utf-8",
                )

            with contextlib.redirect_stderr(io.StringIO()) as errors:
                rc = self.runtime.run_bootstrap(
                    config_home=config_home,
                    state_dir=state_dir,
                    inspector_sha256=inspector_sha,
                    community_ids=["bat"],
                    frontier_fn=lambda _cache, _ids: [bat_entry],
                    apply_fn=apply_fn,
                    sleep_fn=lambda s: now.__setitem__(0, now[0] + s),
                    monotonic=lambda: now[0],
                    timeout_seconds=3.0,
                )

            self.assertEqual(rc, 0)
            self.assertIn(str(status), errors.getvalue())
            self.assertIn("status_published=False", errors.getvalue())
            self.assertIn("failed to write bootstrap status", errors.getvalue())
            self.assertTrue(status.is_dir())


class CommunityCacheInspectorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.inspector_path = Path(os.environ["THEME_COMMUNITY_INSPECTOR"])
        cls.inspector = _load_module("cache_inspector_under_test", cls.inspector_path)

    def _populate_case(
        self,
        cache_root: Path,
        manifest_text: str,
        extra_catalog_fields: dict[str, object] | None = None,
    ) -> None:
        fixture_dir = cache_root / "fixture"
        fixture_dir.mkdir(parents=True)
        files = [
            {"name": "template.toml", "md5": _md5_hex(manifest_text)},
            {"name": "theme.css", "md5": _md5_hex(THEME_TEXT)},
            {"name": "apply.sh", "md5": _md5_hex(HOOK_TEXT)},
        ]
        catalog_entry: dict[str, object] = {"name": "fixture", "files": files}
        if extra_catalog_fields:
            catalog_entry.update(extra_catalog_fields)

        (cache_root / "catalog.json").write_text(
            json.dumps([catalog_entry]),
            encoding="utf-8",
        )
        (fixture_dir / "template.toml").write_text(manifest_text, encoding="utf-8")
        (fixture_dir / "theme.css").write_text(THEME_TEXT, encoding="utf-8")
        (fixture_dir / "apply.sh").write_text(HOOK_TEXT, encoding="utf-8")
        (fixture_dir / ".noctalia-cache.json").write_text(
            json.dumps({"files": {item["name"]: item["md5"] for item in files}}),
            encoding="utf-8",
        )

    def _report(self, cache_root: Path, *ids: str) -> dict:
        result = subprocess.run(
            [sys.executable, str(self.inspector_path), "--json", str(cache_root), *ids],
            capture_output=True,
            text=True,
            check=True,
        )
        return json.loads(result.stdout)

    def test_valid_cache_and_missing_id(self) -> None:
        with tempfile.TemporaryDirectory(prefix="community-cache-valid-") as tmp:
            cache_root = Path(tmp) / "cache"
            self._populate_case(cache_root, VALID_MANIFEST)

            report = self._report(cache_root, "fixture", "missing")
            self.assertEqual(report["version"], 1)
            self.assertEqual(report["selected_ids"], ["fixture", "missing"])
            self.assertEqual(report["current_ids"], ["fixture"])
            self.assertTrue(report["ids"][0]["observed"])
            self.assertTrue(report["ids"][0]["rerender_ready"])
            self.assertTrue(report["ids"][0]["current"])
            first_fp = report["ids"][0]["content_fingerprint"]
            self.assertRegex(first_fp, r"^[0-9a-f]{64}$")
            self.assertFalse(report["ids"][1]["observed"])
            self.assertFalse(report["ids"][1]["current"])

            # Unchanged content yields a stable fingerprint.
            self.assertEqual(
                self.inspector.current_frontier(cache_root, ["fixture", "missing"]),
                [f"fixture:{first_fp}"],
            )

            # Updating the catalog generation for the same ID changes its fingerprint.
            cache_root_v2 = Path(tmp) / "cache-v2"
            self._populate_case(
                cache_root_v2,
                VALID_MANIFEST + "# generation 2\n",
            )
            report_v2 = self._report(cache_root_v2, "fixture")
            second_fp = report_v2["ids"][0]["content_fingerprint"]
            self.assertTrue(report_v2["ids"][0]["current"])
            self.assertNotEqual(first_fp, second_fp)

    def test_corrupt_metadata_in_one_template_does_not_abort_valid_templates(self) -> None:
        with tempfile.TemporaryDirectory(prefix="community-cache-corrupt-int-") as tmp:
            cache_root = Path(tmp) / "cache"
            self._populate_case(cache_root, VALID_MANIFEST)

            # Add a second catalogued template whose metadata JSON contains a 5,000-digit
            # integer (triggers ValueError under Python's int string conversion limit).
            bad_dir = cache_root / "broken"
            bad_dir.mkdir(parents=True)
            bad_manifest = VALID_MANIFEST.replace("fixture", "broken")
            bad_files = [
                {"name": "template.toml", "md5": _md5_hex(bad_manifest)},
                {"name": "theme.css", "md5": _md5_hex(THEME_TEXT)},
                {"name": "apply.sh", "md5": _md5_hex(HOOK_TEXT)},
            ]
            catalog = json.loads((cache_root / "catalog.json").read_text(encoding="utf-8"))
            catalog.append({"name": "broken", "files": bad_files})
            (cache_root / "catalog.json").write_text(json.dumps(catalog), encoding="utf-8")
            (bad_dir / "template.toml").write_text(bad_manifest, encoding="utf-8")
            (bad_dir / "theme.css").write_text(THEME_TEXT, encoding="utf-8")
            (bad_dir / "apply.sh").write_text(HOOK_TEXT, encoding="utf-8")
            (bad_dir / ".noctalia-cache.json").write_text(
                '{"files": {"huge": ' + ("9" * 5000) + "}}",
                encoding="utf-8",
            )

            report = self._report(cache_root, "broken", "fixture")
            by_id = {entry["id"]: entry for entry in report["ids"]}
            self.assertFalse(by_id["broken"]["current"])
            self.assertEqual(by_id["broken"]["reason"], "metadata_not_current")
            self.assertTrue(by_id["fixture"]["current"])

    def test_byte_drift_invalidates_current_and_clears_frontier(self) -> None:
        with tempfile.TemporaryDirectory(prefix="community-cache-drift-") as tmp:
            cache_root = Path(tmp) / "cache"
            self._populate_case(cache_root, VALID_MANIFEST)

            with (cache_root / "fixture" / "theme.css").open("a", encoding="utf-8") as fh:
                fh.write("\n/* drift */\n")

            drift = self._report(cache_root, "fixture")
            state = drift["ids"][0]
            self.assertTrue(state["observed"])
            self.assertTrue(state["rerender_ready"])
            self.assertTrue(state["metadata_current"])
            self.assertFalse(state["bytes_current"])
            self.assertFalse(state["current"])
            self.assertEqual(self.inspector.current_frontier(cache_root, ["fixture"]), [])

    def test_uncatalogued_hook_dependency_rejected(self) -> None:
        manifest = """\
[catalog.fixture]
name = "Fixture"
category = "test"

[templates.fixture]
input_path = "theme.css"
output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
post_hook = "bash '{{ config_dir }}/uncatalogued.sh'"
"""
        with tempfile.TemporaryDirectory(prefix="community-cache-uncat-") as tmp:
            cache_root = Path(tmp) / "uncatalogued"
            self._populate_case(cache_root, manifest)
            (cache_root / "fixture" / "uncatalogued.sh").write_text(
                HOOK_TEXT,
                encoding="utf-8",
            )

            report = self._report(cache_root, "fixture")
            state = report["ids"][0]
            self.assertFalse(state["rerender_ready"])
            self.assertFalse(state["current"])
            self.assertEqual(state["reason"], "manifest_dependency_not_catalogued")

    def test_manifest_digest_uses_the_bytes_parsed_before_replacement(self):
        inspector = self.inspector
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._populate_case(root, VALID_MANIFEST)
            manifest = root / "fixture" / "template.toml"
            manifest.write_text(VALID_MANIFEST + "# different bytes")
            parse = inspector.tomllib.loads

            def swap_after_parse(text):
                parsed = parse(text)
                manifest.write_text(VALID_MANIFEST)
                return parsed

            with mock.patch.object(inspector.tomllib, "loads", swap_after_parse):
                _, states = inspector.inspect_ids(root, ["fixture"])
            self.assertEqual(manifest.read_text(), VALID_MANIFEST)
            self.assertTrue(states[0].rerender_ready)
            self.assertFalse(states[0].bytes_current)
            self.assertFalse(states[0].current)

    def test_config_dir_requires_a_complete_argument(self):
        for continuation in ("+other", " other", "$suffix", "${suffix}", "'$suffix'"):
            with self.subTest(continuation=continuation), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                manifest = VALID_MANIFEST.replace("apply.sh", "apply.sh" + continuation)
                self._populate_case(root, manifest)
                report = self._report(root, "fixture")
                self.assertEqual(report["ids"][0]["reason"], "manifest_invalid")
                self.assertFalse(report["ids"][0]["current"])

    def test_inline_catalog_topology_rejected(self) -> None:
        with tempfile.TemporaryDirectory(prefix="community-cache-inline-") as tmp:
            cache_root = Path(tmp) / "inline"
            self._populate_case(
                cache_root,
                VALID_MANIFEST,
                extra_catalog_fields={
                    "templates": {
                        "fixture": {
                            "input_path": "theme.css",
                            "output_path": "$XDG_CONFIG_HOME/fixture/theme.css",
                        }
                    }
                },
            )

            report = self._report(cache_root, "fixture")
            state = report["ids"][0]
            self.assertFalse(state["current"])
            self.assertEqual(state["reason"], "inline_catalog_topology_unsupported")

    def test_invalid_manifests_rejected(self) -> None:
        cases = {
            "corrupt-toml": "not valid toml [",
            "traversal": """\
[catalog.fixture]
name = "Fixture"
category = "test"

[templates.fixture]
input_path = "../evil"
output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
""",
            "malformed-modes": """\
[catalog.fixture]
name = "Fixture"
category = "test"

[templates.fixture]
input_path = "theme.css"
input_path_modes = { dark = "theme.css" }
output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
""",
            "nul-byte": """\
[catalog.fixture]
name = "Fixture"
category = "test"

[templates.fixture]
input_path = "theme\\u0000.css"
output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
""",
            "unparsed-config-dir": """\
[catalog.fixture]
name = "Fixture"
category = "test"

[templates.fixture]
input_path = "theme.css"
output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
post_hook = "bash '{{ config_dir }}/apply.sh' && echo '{{ config_dir }}/$var'"
""",
        }
        with tempfile.TemporaryDirectory(prefix="community-cache-invalid-") as tmp:
            for case_name, manifest in cases.items():
                with self.subTest(case=case_name):
                    cache_root = Path(tmp) / case_name
                    self._populate_case(cache_root, manifest)
                    report = self._report(cache_root, "fixture")
                    state = report["ids"][0]
                    self.assertFalse(state["rerender_ready"])
                    self.assertFalse(state["current"])
                    self.assertEqual(state["reason"], "manifest_invalid")

    def test_symlinked_subdirectory_rejected(self) -> None:
        manifest = """\
[catalog.fixture]
name = "Fixture"
category = "test"

[templates.fixture]
input_path = "sub/theme.css"
output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
"""
        with tempfile.TemporaryDirectory(prefix="community-cache-symlink-dir-") as tmp:
            root = Path(tmp)
            cache_root = root / "cache"
            outside = root / "outside"
            outside.mkdir()
            (outside / "theme.css").write_text(THEME_TEXT, encoding="utf-8")
            fixture_dir = cache_root / "fixture"
            fixture_dir.mkdir(parents=True)
            (fixture_dir / "sub").symlink_to(outside)
            files = [
                {"name": "template.toml", "md5": _md5_hex(manifest)},
                {"name": "sub/theme.css", "md5": _md5_hex(THEME_TEXT)},
            ]
            (cache_root / "catalog.json").write_text(
                json.dumps([{"name": "fixture", "files": files}]),
                encoding="utf-8",
            )
            (fixture_dir / "template.toml").write_text(manifest, encoding="utf-8")
            (fixture_dir / ".noctalia-cache.json").write_text(
                json.dumps({"files": {item["name"]: item["md5"] for item in files}}),
                encoding="utf-8",
            )

            report = self._report(cache_root, "fixture")
            state = report["ids"][0]
            self.assertFalse(state["rerender_ready"])
            self.assertFalse(state["bytes_current"])
            self.assertFalse(state["current"])
            self.assertEqual(state["reason"], "manifest_dependency_missing")

    def test_null_name_falls_back_to_id_and_regular_file_root_counts_as_observed(self) -> None:
        with tempfile.TemporaryDirectory(prefix="community-cache-edges-") as tmp:
            cache_root = Path(tmp) / "cache"
            self._populate_case(cache_root, VALID_MANIFEST)
            catalog = json.loads((cache_root / "catalog.json").read_text(encoding="utf-8"))
            catalog[0]["name"] = None
            catalog[0]["id"] = "fixture"
            (cache_root / "catalog.json").write_text(json.dumps(catalog), encoding="utf-8")

            # Corrupt template root (a regular file instead of directory) must be reported observed=True.
            (cache_root / "corrupt-root").write_text("not a directory", encoding="utf-8")

            report = self._report(cache_root, "fixture", "corrupt-root")
            by_id = {entry["id"]: entry for entry in report["ids"]}
            self.assertTrue(by_id["fixture"]["current"])
            self.assertTrue(by_id["corrupt-root"]["observed"])
            self.assertFalse(by_id["corrupt-root"]["current"])


def main() -> int:
    suite_name = sys.argv[1] if len(sys.argv) > 1 else "all"
    loader = unittest.defaultTestLoader
    suite = unittest.TestSuite()
    if suite_name in ("runtime", "all"):
        suite.addTests(loader.loadTestsFromTestCase(ThemeReceiptHookTests))
        suite.addTests(loader.loadTestsFromTestCase(ApplyCommunityThemesTests))
    if suite_name in ("cache", "all"):
        suite.addTests(loader.loadTestsFromTestCase(CommunityCacheInspectorTests))
    if suite.countTestCases() == 0:
        print(f"Unknown test suite: {suite_name}", file=sys.stderr)
        return 2
    runner = unittest.TextTestRunner(verbosity=2)
    return 0 if runner.run(suite).wasSuccessful() else 1


if __name__ == "__main__":
    raise SystemExit(main())
