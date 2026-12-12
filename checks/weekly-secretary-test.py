#!/usr/bin/env python3
"""Focused unit tests for the SecondBrain weekly secretary runner."""

from __future__ import annotations

import contextlib
import datetime as dt
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock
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


def _clean_audit_factory(phases: list[str]):
    def clean_audit(phase: str) -> dict[str, object]:
        phases.append(phase)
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

    return clean_audit


class WeeklySecretaryTests(unittest.TestCase):
    def test_noop_cannot_hide_review_or_truncation(self):
        for owners, truncated in ((["Logs/2026/W04.md"], False), ([], True)):
            with self.subTest(owners=owners, truncated=truncated):
                with self.assertRaisesRegex(SECRETARY.SecretaryError, "bounded review"):
                    SECRETARY.validate_secretary_output(
                        {"status": "no-op", "processed_owners": [], "summary": "Clean."},
                        dirty_owners=[], review_owners=owners, attention_truncated=truncated,
                    )

    def test_final_audit_surfaces_new_gaps_staleness_and_truncation(self):
        now = dt.datetime(2026, 10, 22, tzinfo=KST)
        current = SECRETARY.owner_for_date(now)

        def audit(phase):
            response = _clean_audit_factory([])(phase)
            if phase == "post-synthesis":
                response["result"].update(
                    attention_owners=["Logs/2026/W12.md", "Logs/2026/W13.md"],
                    capture_gap_owners=["Logs/2026/W12.md"],
                    synthesis_stale_owners=["Logs/2026/W13.md"],
                    attention_owner_count=5, attention_owners_truncated=True,
                )
            return response

        def apply(_prompt, path):
            path.write_text(json.dumps({
                "status": "applied", "processed_owners": [current], "summary": "Updated current week.",
            }))

        for dirty in (False, True):
            with self.subTest(dirty=dirty), tempfile.TemporaryDirectory() as td:
                result = SECRETARY.run_secretary(
                    audit_fn=audit, invoke_codex_fn=apply, prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now, runtime_parent=Path(td),
                    get_activity_fn=lambda owner, purpose: (0, {"ok": True, "result": {
                        "exists": True, "dirty": dirty and owner == current and purpose == "preflight",
                        "event_count": 1, "diagnostics": [],
                    }}),
                )
                self.assertEqual(result["status"], "needs-review")
                self.assertEqual(result["processed_owners"], [current] if dirty else [])
                self.assertIn("Capture gaps in Logs/2026/W12.md", result["summary"])
                self.assertIn("Stale synthesis in Logs/2026/W13.md", result["summary"])
                self.assertIn("truncated", result["summary"])

    def _run_main_with_mocked_subprocesses(self, handler) -> tuple[int, str, str]:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            sb = root / "sb"
            sb.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            sb.chmod(0o700)
            prompt = root / "prompt.md"
            prompt.write_text("owners=@@OWNERS_JSON@@\n", encoding="utf-8")
            codex_home = root / "codex"
            codex_home.mkdir()
            (codex_home / "synth.config.toml").write_text("", encoding="utf-8")
            runtime = root / "runtime"
            runtime.mkdir(mode=0o700)
            stdout, stderr = io.StringIO(), io.StringIO()
            env = {**os.environ, "CODEX_HOME": str(codex_home), "XDG_RUNTIME_DIR": str(runtime)}
            argv = [
                "--bridge-cli", str(root / "bridge"),
                "--secondbrain-cli", str(sb),
                "--codex-bin", str(root / "codex-bin"),
                "--codex-profile", "synth",
                "--vault-root", str(root / "vault"),
                "--secondbrain-state-root", str(root / "state"),
                "--workspace", str(root / "ws"),
                "--prompt-file", str(prompt),
                "--output-schema", str(root / "schema.json"),
            ]
            with (
                mock.patch.dict(os.environ, env, clear=True),
                mock.patch("subprocess.run", side_effect=handler),
                contextlib.redirect_stdout(stdout),
                contextlib.redirect_stderr(stderr),
            ):
                rc = SECRETARY.main(argv)
            return rc, stdout.getvalue(), stderr.getvalue()

    def test_failed_children_and_activity_responses_are_redacted(self):
        clean_audit_json = json.dumps(_clean_audit_factory([])("pre-synthesis"))

        def audit_failure(cmd, **_kwargs):
            return subprocess.CompletedProcess(cmd, 70, "SECRET stdout", "SECRET stderr")

        rc, out, err = self._run_main_with_mocked_subprocesses(audit_failure)
        self.assertNotEqual(rc, 0)
        self.assertNotIn("SECRET", out + err)

        cases = [
            lambda _req: (70, "SECRET stdout", "SECRET stderr"),
            lambda req: (
                70,
                json.dumps({
                    "schema": "secondbrain.response.v1",
                    "request_id": req["request_id"],
                    "operation": "activity.get",
                    "ok": False,
                    "exit_code": 70,
                    "error": {"code": "BAD", "message": "SECRET"},
                    "result": None,
                }),
                "SECRET stderr",
            ),
            lambda req: (
                0,
                json.dumps({
                    "schema": "secondbrain.response.v1",
                    "request_id": req["request_id"],
                    "operation": "activity.get",
                    "ok": True,
                    "exit_code": 0,
                    "error": None,
                    "result": {"diagnostics": [], "events": ["SECRET"]},
                }),
                "",
            ),
        ]
        for idx, respond in enumerate(cases):
            with self.subTest(case=idx):
                def handler(cmd, **kwargs):
                    if Path(cmd[0]).name == "bridge":
                        return subprocess.CompletedProcess(cmd, 0, clean_audit_json, "")
                    req = json.loads(kwargs["input"])
                    code, stdout, stderr = respond(req)
                    return subprocess.CompletedProcess(cmd, code, stdout, stderr)

                rc, out, err = self._run_main_with_mocked_subprocesses(handler)
                self.assertNotEqual(rc, 0)
                self.assertNotIn("SECRET", out + err)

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

    def test_run_secretary_noop_skips_codex_and_audits_both_phases(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        audit_phases: list[str] = []
        with tempfile.TemporaryDirectory() as td:
            res = SECRETARY.run_secretary(
                audit_fn=_clean_audit_factory(audit_phases),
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

    def test_run_secretary_applied_renders_prompt_and_verifies_readback(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        current_owner = SECRETARY.owner_for_date(now_dt)
        audit_phases: list[str] = []
        state = {"dirty": True}
        captured_prompts: list[str] = []

        def get_activity(owner: str, _purpose: str) -> tuple[int, dict[str, object]]:
            is_current = owner == current_owner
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
                    "processed_owners": [current_owner],
                    "summary": "Synthesized weekly log.",
                }),
                encoding="utf-8",
            )

        with tempfile.TemporaryDirectory() as td:
            applied = SECRETARY.run_secretary(
                audit_fn=_clean_audit_factory(audit_phases),
                get_activity_fn=get_activity,
                invoke_codex_fn=fake_codex,
                prompt_template="now=@@NOW@@ owners=@@OWNERS_JSON@@ rev=@@REVIEW_OWNERS_JSON@@ trunc=@@ATTENTION_TRUNCATED@@ omit=@@OMITTED_ATTENTION_COUNT@@",
                now_dt=now_dt,
                runtime_parent=Path(td),
            )
        self.assertEqual(applied["status"], "applied")
        self.assertEqual(len(captured_prompts), 1)
        self.assertIn(current_owner, captured_prompts[0])
        self.assertEqual(audit_phases, ["pre-synthesis", "post-synthesis"])

    def test_run_secretary_rejects_noop_when_dirty_owner_remains_dirty(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        current_owner = SECRETARY.owner_for_date(now_dt)

        def get_activity(owner: str, _purpose: str) -> tuple[int, dict[str, object]]:
            is_current = owner == current_owner
            return (
                0,
                {
                    "ok": True,
                    "result": {
                        "exists": True,
                        "dirty": is_current,
                        "event_count": 3 if is_current else 0,
                        "diagnostics": [],
                    },
                },
            )

        def fake_noop_codex(_prompt: str, out_path: Path) -> None:
            out_path.write_text(
                json.dumps({
                    "status": "no-op",
                    "processed_owners": [],
                    "summary": "Claimed no-op while still dirty.",
                }),
                encoding="utf-8",
            )

        with tempfile.TemporaryDirectory() as td:
            with self.assertRaisesRegex(SECRETARY.SecretaryError, "noop-readback"):
                SECRETARY.run_secretary(
                    audit_fn=_clean_audit_factory([]),
                    get_activity_fn=get_activity,
                    invoke_codex_fn=fake_noop_codex,
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )

    def test_run_secretary_routes_exit_6_diagnostics_to_needs_review(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        current_owner = SECRETARY.owner_for_date(now_dt)

        def get_activity(owner: str, _purpose: str) -> tuple[int, dict[str, object]]:
            if owner == current_owner:
                return (
                    6,
                    {
                        "ok": True,
                        "exit_code": 6,
                        "result": {
                            "exists": True,
                            "dirty": False,
                            "event_count": 0,
                            "diagnostics": ["marker conflict"],
                        },
                    },
                )
            return (
                0,
                {"ok": True, "result": {"exists": True, "dirty": False, "event_count": 0, "diagnostics": []}},
            )

        with tempfile.TemporaryDirectory() as td:
            res = SECRETARY.run_secretary(
                audit_fn=_clean_audit_factory([]),
                get_activity_fn=get_activity,
                invoke_codex_fn=lambda _p, _o: self.fail("codex must not run without dirty owners"),
                prompt_template="owners=@@OWNERS_JSON@@",
                now_dt=now_dt,
                runtime_parent=Path(td),
            )
        self.assertEqual(res["status"], "needs-review")
        self.assertIn(current_owner, str(res["summary"]))

    def test_run_secretary_propagates_preflight_failure_exit_code_and_rejects_non_object_result(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        with tempfile.TemporaryDirectory() as td:
            with self.assertRaises(SECRETARY.SecretaryError) as ctx:
                SECRETARY.run_secretary(
                    audit_fn=_clean_audit_factory([]),
                    get_activity_fn=lambda _owner, _purpose: (
                        7,
                        {"ok": False, "error": {"code": "vault_locked"}},
                    ),
                    invoke_codex_fn=lambda _p, _o: self.fail("codex must not run"),
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )
            self.assertEqual(ctx.exception.exit_code, 7)

            with self.assertRaisesRegex(SECRETARY.SecretaryError, "non-object result"):
                SECRETARY.run_secretary(
                    audit_fn=_clean_audit_factory([]),
                    get_activity_fn=lambda _owner, _purpose: (0, {"ok": True, "result": "bad"}),
                    invoke_codex_fn=lambda _p, _o: self.fail("codex must not run"),
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )

            with self.assertRaisesRegex(SECRETARY.SecretaryError, "ok!=true"):
                SECRETARY.run_secretary(
                    audit_fn=_clean_audit_factory([]),
                    get_activity_fn=lambda _owner, _purpose: (
                        0,
                        {"ok": False, "result": {"exists": True, "dirty": False, "event_count": 0, "diagnostics": []}},
                    ),
                    invoke_codex_fn=lambda _p, _o: self.fail("codex must not run"),
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )

            with self.assertRaisesRegex(SECRETARY.SecretaryError, "malformed activity fields"):
                SECRETARY.run_secretary(
                    audit_fn=_clean_audit_factory([]),
                    get_activity_fn=lambda _owner, _purpose: (
                        0,
                        {"ok": True, "result": {"exists": "yes", "dirty": True, "event_count": 1, "diagnostics": []}},
                    ),
                    invoke_codex_fn=lambda _p, _o: self.fail("codex must not run"),
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )

    def test_missing_profile_fails_closed_with_diagnostic(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_sb = root / "secondbrain"
            fake_sb.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            os.chmod(fake_sb, 0o700)
            prompt_file = root / "prompt.md"
            prompt_file.write_text("prompt", encoding="utf-8")
            codex_home = root / "codex-home"
            codex_home.mkdir()
            stderr = io.StringIO()
            with (
                mock.patch.dict(
                    os.environ,
                    {"CODEX_HOME": str(codex_home), "XDG_RUNTIME_DIR": str(root)},
                ),
                contextlib.redirect_stderr(stderr),
            ):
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
            self.assertIn("codex profile missing", stderr.getvalue())

    def test_capture_gap_pinned_owner_outside_attention_limit_is_excluded_from_writes(self) -> None:
        audit_result = {
            "attention_owners": [
                "Logs/2026/W01.md",
                "Logs/2026/W02.md",
                "Logs/2026/W03.md",
            ],
            "capture_gap_owners": ["Logs/2026/W01.md"],
            "synthesis_stale_owners": ["Logs/2026/W02.md"],
            "attention_owner_count": 3,
            "attention_owners_truncated": False,
        }
        inv = SECRETARY.build_owner_inventory(
            audit_result,
            current_owner="Logs/2026/W04.md",
            previous_owner="Logs/2026/W01.md",
            attention_limit=1,
        )
        self.assertIn("Logs/2026/W01.md", inv["capture_gaps"])
        self.assertNotIn("Logs/2026/W01.md", inv["owners"])
        with self.assertRaisesRegex(SECRETARY.SecretaryError, "attention_limit must be positive"):
            SECRETARY.build_owner_inventory(
                audit_result,
                current_owner="Logs/2026/W04.md",
                previous_owner="Logs/2026/W03.md",
                attention_limit=0,
            )

    def test_non_6_process_exit_with_body_exit_code_6_still_fails(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        with tempfile.TemporaryDirectory() as td:
            with self.assertRaises(SECRETARY.SecretaryError) as ctx:
                SECRETARY.run_secretary(
                    audit_fn=_clean_audit_factory([]),
                    get_activity_fn=lambda _owner, _purpose: (
                        70,
                        {
                            "ok": True,
                            "exit_code": 6,
                            "result": {
                                "exists": True,
                                "dirty": False,
                                "event_count": 0,
                                "diagnostics": ["spoofed"],
                            },
                        },
                    ),
                    invoke_codex_fn=lambda _p, _o: self.fail("codex must not run"),
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )
            self.assertEqual(ctx.exception.exit_code, 70)

    def test_invalid_utf8_codex_output_raises_secretary_error(self) -> None:
        now_dt = dt.datetime(2026, 10, 22, 21, 30, tzinfo=KST)
        current_owner = SECRETARY.owner_for_date(now_dt)
        with tempfile.TemporaryDirectory() as td:
            with self.assertRaisesRegex(SECRETARY.SecretaryError, "failed to read Codex output"):
                SECRETARY.run_secretary(
                    audit_fn=_clean_audit_factory([]),
                    get_activity_fn=lambda owner, _purpose: (
                        0,
                        {
                            "ok": True,
                            "result": {
                                "exists": True,
                                "dirty": owner == current_owner,
                                "event_count": 1 if owner == current_owner else 0,
                                "diagnostics": [],
                            },
                        },
                    ),
                    invoke_codex_fn=lambda _p, out_path: out_path.write_bytes(b"\xff\xfe"),
                    prompt_template="owners=@@OWNERS_JSON@@",
                    now_dt=now_dt,
                    runtime_parent=Path(td),
                )

    def test_call_get_activity_enforces_response_envelope_correlation_and_unique_keys(self) -> None:
        clean_audit_json = json.dumps(_clean_audit_factory([])("pre-synthesis"))

        def make_env(req: dict[str, object]) -> dict[str, object]:
            return {
                "schema": "secondbrain.response.v1",
                "request_id": req["request_id"],
                "operation": "activity.get",
                "ok": True,
                "exit_code": 0,
                "error": None,
                "result": {"exists": True, "dirty": False, "event_count": 0, "diagnostics": []},
            }

        def run_with(make_stdout):
            def handler(cmd, **kwargs):
                if Path(cmd[0]).name == "bridge":
                    return subprocess.CompletedProcess(cmd, 0, clean_audit_json, "")
                req = json.loads(kwargs["input"])
                return subprocess.CompletedProcess(cmd, 0, make_stdout(req), "")

            return self._run_main_with_mocked_subprocesses(handler)

        rc, out, _ = run_with(lambda req: json.dumps(make_env(req)))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out)["status"], "no-op")

        mutations = [
            lambda req: json.dumps({**make_env(req), "schema": "other.v1"}),
            lambda req: json.dumps({**make_env(req), "operation": "activity.capture"}),
            lambda req: json.dumps({**make_env(req), "request_id": "wrong-id"}),
            lambda req: json.dumps({**make_env(req), "exit_code": 70}),
            lambda req: json.dumps({**make_env(req), "error": {"code": "BAD"}}),
            lambda req: json.dumps({k: v for k, v in make_env(req).items() if k != "error"}),
            lambda req: (
                '{"schema":"secondbrain.response.v1","schema":"secondbrain.response.v1","request_id":"'
                + str(req["request_id"])
                + '","operation":"activity.get","ok":true,"exit_code":0,"error":null,"result":{}}'
            ),
        ]
        for idx, mutate in enumerate(mutations):
            with self.subTest(mutation=idx):
                rc, _, _ = run_with(mutate)
                self.assertNotEqual(rc, 0)


if __name__ == "__main__":
    _ = unittest.main()
