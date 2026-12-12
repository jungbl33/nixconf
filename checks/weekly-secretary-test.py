#!/usr/bin/env python3
"""Focused unit tests for the SecondBrain weekly secretary runner."""

from __future__ import annotations

import datetime as dt
import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from zoneinfo import ZoneInfo

KST = ZoneInfo("Asia/Seoul")

SECRETARY_PATH = Path(
    os.environ.get(
        "WEEKLY_SECRETARY",
        Path(__file__).resolve().parents[1]
        / "hosts"
        / "orion"
        / "activity-capture"
        / "weekly-secretary.py",
    )
)
SPEC = importlib.util.spec_from_file_location("weekly_secretary", SECRETARY_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError(f"cannot load weekly secretary from {SECRETARY_PATH}")
SECRETARY = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = SECRETARY
SPEC.loader.exec_module(SECRETARY)


class WeeklySecretaryTests(unittest.TestCase):
    def test_build_owner_inventory_bounds_attention_and_holds_capture_gaps(self) -> None:
        audit_result = {
            "attention_owners": [
                "Logs/2026/W01.md",
                "Logs/2026/W02.md",
                "Logs/2026/W03.md",
            ],
            "capture_gap_owners": ["Logs/2026/W03.md"],
            "synthesis_stale_owners": ["Logs/2026/W01.md", "Logs/2026/W02.md"],
            "attention_owner_count": 3,
            "attention_owners_truncated": False,
        }
        inv = SECRETARY.build_owner_inventory(
            audit_result,
            current_owner="Logs/2026/W04.md",
            previous_owner="Logs/2026/W03.md",
            attention_limit=2,
        )
        # Limit=2 selects newest two (W02, W03); W03 is a capture gap so it is
        # held out of candidate owners and placed in capture_gaps.
        self.assertEqual(inv["capture_gaps"], ["Logs/2026/W03.md"])
        self.assertEqual(inv["owners"], ["Logs/2026/W02.md", "Logs/2026/W04.md"])
        self.assertEqual(inv["omitted"], 1)
        self.assertTrue(inv["truncated"])

    def test_validate_secretary_output_enforces_review_and_candidate_bounds(self) -> None:
        status, processed = SECRETARY.validate_secretary_output(
            {
                "status": "applied",
                "processed_owners": ["Logs/2026/W04.md"],
                "summary": "Updated W04.",
            },
            dirty_owners=["Logs/2026/W04.md"],
            review_owners=[],
            attention_truncated=False,
        )
        self.assertEqual(status, "applied")
        self.assertEqual(processed, ["Logs/2026/W04.md"])

        with self.assertRaisesRegex(SECRETARY.SecretaryError, "bounded review condition"):
            SECRETARY.validate_secretary_output(
                {
                    "status": "applied",
                    "processed_owners": ["Logs/2026/W04.md"],
                    "summary": "Claimed applied despite review owner.",
                },
                dirty_owners=["Logs/2026/W04.md"],
                review_owners=["Logs/2026/W03.md"],
                attention_truncated=False,
            )

        with self.assertRaisesRegex(SECRETARY.SecretaryError, "outside bounded candidates"):
            SECRETARY.validate_secretary_output(
                {
                    "status": "needs-review",
                    "processed_owners": ["Logs/2026/W99.md"],
                    "summary": "Out of scope owner.",
                },
                dirty_owners=["Logs/2026/W04.md"],
                review_owners=[],
                attention_truncated=False,
            )

    def test_run_secretary_noop_and_applied_readback_paths(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        audit_phases: list[str] = []

        def clean_audit(phase: str) -> dict[str, object]:
            audit_phases.append(phase)
            return {
                "ok": True,
                "operation": "activity.audit",
                "result": {
                    "status": "audited",
                    "checked_owners": [],
                    "attention_owners": [],
                    "capture_gap_owners": [],
                    "synthesis_stale_owners": [],
                    "attention_owner_count": 0,
                    "attention_owners_truncated": False,
                },
            }

        with tempfile.TemporaryDirectory() as td:
            res = SECRETARY.run_secretary(
                audit_fn=clean_audit,
                get_activity_fn=lambda _owner, _purpose: (
                    0,
                    {"ok": True, "result": {"exists": True, "dirty": False, "event_count": 0, "diagnostics": []}},
                ),
                invoke_codex_fn=lambda _p, _o: self.fail("codex must not run on no-op"),
                prompt_template="now=@@NOW@@ owners=@@OWNERS_JSON@@",
                now_dt=now_dt,
                runtime_parent=Path(td),
            )
            self.assertEqual(res["status"], "no-op")
            self.assertEqual(audit_phases, ["pre-synthesis", "post-synthesis"])

            # Now simulate one dirty owner that becomes clean after Codex applies synthesis.
            state = {"dirty": True}
            captured_prompts: list[str] = []

            def get_activity(owner: str, purpose: str) -> tuple[int, dict[str, object]]:
                is_current = owner == SECRETARY.owner_for_date(now_dt)
                return (
                    0,
                    {
                        "ok": True,
                        "result": {
                            "exists": True,
                            "dirty": state["dirty"] if is_current else False,
                            "event_count": 3 if is_current else 0,
                            "diagnostics": [],
                        },
                    },
                )

            def fake_codex(prompt: str, out_path: Path) -> None:
                captured_prompts.append(prompt)
                state["dirty"] = False
                out_path.write_text(
                    json.dumps({
                        "status": "applied",
                        "processed_owners": [SECRETARY.owner_for_date(now_dt)],
                        "summary": "Synthesized weekly log.",
                    }),
                    encoding="utf-8",
                )

            applied = SECRETARY.run_secretary(
                audit_fn=clean_audit,
                get_activity_fn=get_activity,
                invoke_codex_fn=fake_codex,
                prompt_template="now=@@NOW@@ owners=@@OWNERS_JSON@@ rev=@@REVIEW_OWNERS_JSON@@ trunc=@@ATTENTION_TRUNCATED@@ omit=@@OMITTED_ATTENTION_COUNT@@",
                now_dt=now_dt,
                runtime_parent=Path(td),
            )
            self.assertEqual(applied["status"], "applied")
            self.assertEqual(len(captured_prompts), 1)
            self.assertIn(SECRETARY.owner_for_date(now_dt), captured_prompts[0])

            # Reject no-op output when the dirty owner is still dirty on readback.
            state["dirty"] = True

            def fake_noop_codex(_prompt: str, out_path: Path) -> None:
                out_path.write_text(
                    json.dumps({
                        "status": "no-op",
                        "processed_owners": [],
                        "summary": "Claimed no-op while still dirty.",
                    }),
                    encoding="utf-8",
                )

            with self.assertRaisesRegex(SECRETARY.SecretaryError, "noop-readback"):
                SECRETARY.run_secretary(
                    audit_fn=clean_audit,
                    get_activity_fn=get_activity,
                    invoke_codex_fn=fake_noop_codex,
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )

    def test_codex_profile_command_and_missing_profile_fail_closed(self) -> None:
        cmd = SECRETARY.build_codex_command(
            codex_bin=Path("/nix/store/codex/bin/codex"),
            codex_profile="weekly-secretary",
            workspace=Path("/tmp/ws"),
            output_schema=Path("/tmp/schema.json"),
            output_path=Path("/tmp/out.json"),
            prompt="hello",
        )
        self.assertNotIn("-c", cmd)
        self.assertNotIn("--config", cmd)
        self.assertEqual(
            cmd[:10],
            [
                "/nix/store/codex/bin/codex",
                "--strict-config",
                "-p",
                "weekly-secretary",
                "exec",
                "--ephemeral",
                "-C",
                "/tmp/ws",
                "-s",
                "read-only",
            ],
        )

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_sb = root / "secondbrain"
            fake_sb.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            os.chmod(fake_sb, 0o700)
            prompt_file = root / "prompt.md"
            prompt_file.write_text("prompt", encoding="utf-8")
            codex_home = root / "codex-home"
            codex_home.mkdir()
            prev_codex_home = os.environ.get("CODEX_HOME")
            prev_xdg = os.environ.get("XDG_RUNTIME_DIR")
            try:
                os.environ["CODEX_HOME"] = str(codex_home)
                os.environ["XDG_RUNTIME_DIR"] = str(root)
                rc = SECRETARY.main([
                    "--bridge-cli", str(root / "bridge"),
                    "--secondbrain-cli", str(fake_sb),
                    "--vault-root", str(root),
                    "--secondbrain-state-root", str(root),
                    "--prompt-file", str(prompt_file),
                    "--codex-bin", "/nonexistent/codex",
                    "--codex-profile", "weekly-secretary",
                    "--workspace", str(root),
                    "--output-schema", str(root / "schema.json"),
                ])
                self.assertEqual(rc, 1)
            finally:
                if prev_codex_home is None:
                    os.environ.pop("CODEX_HOME", None)
                else:
                    os.environ["CODEX_HOME"] = prev_codex_home
                if prev_xdg is None:
                    os.environ.pop("XDG_RUNTIME_DIR", None)
                else:
                    os.environ["XDG_RUNTIME_DIR"] = prev_xdg


if __name__ == "__main__":
    _ = unittest.main()
