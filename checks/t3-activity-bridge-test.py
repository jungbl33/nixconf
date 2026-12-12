#!/usr/bin/env python3
"""Focused replay and reconstruction checks for the T3 activity bridge."""

from __future__ import annotations

import contextlib
import datetime as dt
import errno
import fcntl
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from collections.abc import Callable
from pathlib import Path
from typing import cast
from unittest import mock
from zoneinfo import ZoneInfo


JsonObject = dict[str, object]

BRIDGE_PATH = Path(
    os.environ.get(
        "T3_ACTIVITY_BRIDGE",
        Path(__file__).resolve().parents[1]
        / "hosts"
        / "orion"
        / "activity-capture"
        / "t3-activity-bridge.py",
    )
)
SPEC = importlib.util.spec_from_file_location("t3_activity_bridge", BRIDGE_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError(f"cannot load bridge module from {BRIDGE_PATH}")
BRIDGE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = BRIDGE
SPEC.loader.exec_module(BRIDGE)


KST = ZoneInfo("Asia/Seoul")


def write_private_json(path: Path, value: object) -> None:
    _ = path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
    path.chmod(0o600)


def as_object(value: object) -> JsonObject:
    if not isinstance(value, dict):
        raise AssertionError("expected JSON object")
    return cast(JsonObject, value)


def as_list(value: object) -> list[object]:
    if not isinstance(value, list):
        raise AssertionError("expected JSON array")
    return cast(list[object], value)


def utterances(payload: JsonObject) -> list[JsonObject]:
    return [as_object(item) for item in as_list(payload["utterances"])]


def _occurred_at(sequence: int) -> str:
    return (
        dt.datetime(2026, 8, 30, tzinfo=KST) + dt.timedelta(minutes=sequence)
    ).isoformat()


def _thread_event(
    sequence: int,
    event_id: str,
    event_type: str,
    payload: dict[str, object],
    *,
    thread_id: str = "thread-1",
) -> dict[str, object]:
    return {
        "sequence": sequence,
        "eventId": event_id,
        "aggregateKind": "thread",
        "aggregateId": thread_id,
        "occurredAt": _occurred_at(sequence),
        "type": event_type,
        "payload": payload,
    }


def message_event(
    sequence: int,
    event_id: str,
    *,
    role: str,
    text: str,
    streaming: bool,
    message_id: str,
    thread_id: str = "thread-1",
    turn_id: str | None = None,
    attachments: list[dict[str, object]] | None = None,
) -> dict[str, object]:
    created_at = _occurred_at(sequence)
    return _thread_event(
        sequence,
        event_id,
        "thread.message-sent",
        {
            "threadId": thread_id,
            "messageId": message_id,
            "role": role,
            "text": text,
            "turnId": turn_id,
            "streaming": streaming,
            "createdAt": created_at,
            "updatedAt": created_at,
            **({"attachments": attachments} if attachments is not None else {}),
        },
        thread_id=thread_id,
    )


def turn_start_event(
    sequence: int,
    event_id: str,
    *,
    message_id: str,
    thread_id: str = "thread-1",
) -> dict[str, object]:
    return _thread_event(
        sequence,
        event_id,
        "thread.turn-start-requested",
        {
            "threadId": thread_id,
            "messageId": message_id,
            "createdAt": _occurred_at(sequence),
        },
        thread_id=thread_id,
    )


def session_set_event(
    sequence: int,
    event_id: str,
    *,
    status: str,
    turn_id: str | None = None,
    thread_id: str = "thread-1",
    provider_name: str = "codex",
) -> dict[str, object]:
    return _thread_event(
        sequence,
        event_id,
        "thread.session-set",
        {
            "threadId": thread_id,
            "session": {
                "threadId": thread_id,
                "status": status,
                "providerName": provider_name,
                "activeTurnId": turn_id,
                "updatedAt": _occurred_at(sequence),
            },
        },
        thread_id=thread_id,
    )


def turn_interrupt_event(
    sequence: int,
    event_id: str,
    *,
    turn_id: str | None = None,
    thread_id: str = "thread-1",
) -> dict[str, object]:
    return _thread_event(
        sequence,
        event_id,
        "thread.turn-interrupt-requested",
        {
            "threadId": thread_id,
            "turnId": turn_id,
            "createdAt": _occurred_at(sequence),
        },
        thread_id=thread_id,
    )


def thread_settled_event(
    sequence: int,
    event_id: str,
    *,
    thread_id: str = "thread-1",
) -> dict[str, object]:
    occurred_at = _occurred_at(sequence)
    return _thread_event(
        sequence,
        event_id,
        "thread.settled",
        {
            "threadId": thread_id,
            "settledAt": occurred_at,
            "updatedAt": occurred_at,
        },
        thread_id=thread_id,
    )


class ActivityBridgeTests(unittest.TestCase):
    def test_interrupted_run_releases_lock(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state.json"
            state.write_text("not-json", encoding="utf-8")
            os.chmod(state, 0o600)

            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=lambda _payload: None,
                clock=lambda: dt.datetime.now(KST),
            )

            with self.assertRaises(BRIDGE.BridgeDataError):
                _ = bridge.inspect_once()

            with state.with_name("state.json.lock").open("rb") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

            state.unlink()

            def interrupt_clock() -> dt.datetime:
                raise KeyboardInterrupt

            interrupted_bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=lambda _payload: None,
                clock=interrupt_clock,
            )
            with self.assertRaises(KeyboardInterrupt):
                _ = interrupted_bridge.drain_once()

            with state.with_name("state.json.lock").open("rb") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_plain_user_statement_stays_neutral(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            events = [
                message_event(
                    1,
                    "event-user-report",
                    role="user",
                    text="오늘 수학 책을 살펴봤어요.",
                    streaming=False,
                    message_id="message-user-report",
                ),
                turn_start_event(
                    2,
                    "event-start-report",
                    message_id="message-user-report",
                ),
                session_set_event(
                    3,
                    "event-running-report",
                    turn_id="turn-report",
                    status="running",
                ),
                message_event(
                    4,
                    "event-complete-report",
                    role="assistant",
                    text="",
                    streaming=False,
                    message_id="message-assistant-report",
                    turn_id="turn-report",
                ),
                session_set_event(
                    5,
                    "event-ready-report",
                    status="ready",
                ),
            ]
            for event in events:
                write_private_json(inbox / f"{event['sequence']}.json", event)
            captured: list[dict[str, object]] = []
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                clock=lambda: dt.datetime(2026, 8, 30, 11, tzinfo=KST),
            )

            _ = bridge.drain_once()

            captured_utterances = utterances(captured[0])
            self.assertEqual(captured_utterances[0]["act"], "utterance")
            self.assertEqual(captured[0]["event_id"], "t3:event:event-user-report")
            self.assertEqual(captured[0]["surface"], "t3")
            self.assertEqual(captured[0]["provider"], "codex")

    def test_reconstructs_retries_and_cleans_raw_files_idempotently(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            events = [
                message_event(
                    1,
                    "event-user",
                    role="user",
                    text="이 책을 읽을까요?",
                    streaming=False,
                    message_id="message-user",
                ),
                turn_start_event(
                    2,
                    "event-start",
                    message_id="message-user",
                ),
                session_set_event(
                    3,
                    "event-running",
                    turn_id="turn-1",
                    status="running",
                    provider_name="future-codex-provider",
                ),
                message_event(
                    4,
                    "event-delta-1",
                    role="assistant",
                    text="첫 ",
                    streaming=True,
                    message_id="message-assistant",
                    turn_id="turn-1",
                ),
                message_event(
                    5,
                    "event-delta-2",
                    role="assistant",
                    text="응답",
                    streaming=True,
                    message_id="message-assistant",
                    turn_id="turn-1",
                ),
                message_event(
                    6,
                    "event-complete",
                    role="assistant",
                    text="",
                    streaming=False,
                    message_id="message-assistant",
                    turn_id="turn-1",
                ),
                session_set_event(
                    7,
                    "event-ready",
                    status="ready",
                    provider_name="future-codex-provider",
                ),
            ]
            for event in events:
                exported: dict[str, object] = event
                if event["sequence"] == 1:
                    exported = {
                        "surface": "future-conversation-surface",
                        "provider": "future-codex-provider",
                        "event": event,
                    }
                write_private_json(inbox / f"{event['sequence']}.json", exported)

            attempts: list[dict[str, object]] = []

            def fail_once(payload: dict[str, object]) -> None:
                attempts.append(payload)
                raise RuntimeError("temporary failure")

            first = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=fail_once,
                clock=lambda: dt.datetime(2026, 8, 30, 12, tzinfo=KST),
            )
            with self.assertRaises(BRIDGE.CaptureDeferred):
                _ = first.drain_once()

            self.assertEqual(list(inbox.glob("*.json")), [])
            self.assertEqual(state.stat().st_mode & 0o777, 0o600)
            self.assertEqual(
                state.with_name(state.name + ".lock").stat().st_mode & 0o777,
                0o600,
            )
            inspection = first.inspect_once()
            self.assertEqual(inspection.ready_count, 1)
            self.assertEqual(inspection.pending_exchanges, 0)
            self.assertEqual(
                inspection.source_events,
                [{
                    "event_id": "future-conversation-surface:event:event-user",
                    "occurred_at": "2026-08-30T00:01:00+09:00",
                }],
            )
            self.assertEqual(len(attempts), 1)
            payload = attempts[0]
            payload_utterances = utterances(payload)
            self.assertEqual(
                payload["event_id"],
                "future-conversation-surface:event:event-user",
            )
            self.assertTrue(
                str(payload["source_ref"]).startswith(
                    "future-conversation-surface:thread:"
                )
            )
            self.assertEqual(payload["admission"], "ambiguous")
            self.assertEqual(payload["surface"], "future-conversation-surface")
            self.assertEqual(payload["provider"], "future-codex-provider")
            self.assertEqual(payload_utterances[0]["act"], "question")
            self.assertEqual(payload_utterances[1]["act"], "utterance")
            self.assertEqual(payload_utterances[1]["excerpt"], "첫 응답")
            self.assertIn(
                "future-codex-provider",
                str(payload_utterances[1]["summary"]),
            )

            captured: list[dict[str, object]] = []
            second = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                clock=lambda: dt.datetime(2026, 8, 30, 13, tzinfo=KST),
            )
            report = second.drain_once()
            self.assertEqual(report.captured_exchanges, 1)
            self.assertEqual(captured, [payload])
            inspection = second.inspect_once()
            self.assertEqual(inspection.ready_count, 0)
            self.assertEqual(inspection.source_events, [])

            # An exporter replay after the successful capture advances nothing,
            # calls nothing, and is still safe to clean from the raw inbox.
            for event in events:
                write_private_json(
                    inbox / f"replay-{event['sequence']}.json",
                    event,
                )
            report = second.drain_once()
            self.assertEqual(report.processed_files, 0)
            self.assertEqual(report.captured_exchanges, 0)
            self.assertEqual(captured, [payload])
            self.assertEqual(list(inbox.glob("*.json")), [])

    def test_interleaved_and_steered_turns_keep_exact_attribution(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            events = [
                message_event(
                    1,
                    "user-a",
                    role="user",
                    text="A 질문",
                    streaming=False,
                    message_id="message-a",
                    thread_id="thread-a",
                ),
                turn_start_event(
                    2,
                    "start-a",
                    thread_id="thread-a",
                    message_id="message-a",
                ),
                session_set_event(
                    3,
                    "running-a",
                    thread_id="thread-a",
                    turn_id="turn-a",
                    status="running",
                ),
                message_event(
                    4,
                    "user-b",
                    role="user",
                    text="B 질문",
                    streaming=False,
                    message_id="message-b",
                    thread_id="thread-b",
                ),
                turn_start_event(
                    5,
                    "start-b",
                    thread_id="thread-b",
                    message_id="message-b",
                ),
                session_set_event(
                    6,
                    "running-b",
                    thread_id="thread-b",
                    turn_id="turn-b",
                    status="running",
                ),
                message_event(
                    7,
                    "delta-b",
                    role="assistant",
                    text="B 응답",
                    streaming=True,
                    message_id="assistant-b",
                    thread_id="thread-b",
                    turn_id="turn-b",
                ),
                message_event(
                    8,
                    "user-c",
                    role="user",
                    text="C로 방향 전환",
                    streaming=False,
                    message_id="message-c",
                    thread_id="thread-a",
                ),
                turn_start_event(
                    9,
                    "start-c",
                    thread_id="thread-a",
                    message_id="message-c",
                ),
                turn_interrupt_event(
                    10,
                    "interrupt-a",
                    thread_id="thread-a",
                    turn_id="turn-a",
                ),
                session_set_event(
                    11,
                    "running-c",
                    thread_id="thread-a",
                    turn_id="turn-c",
                    status="running",
                ),
                message_event(
                    12,
                    "late-a",
                    role="assistant",
                    text="늦은 A 응답",
                    streaming=True,
                    message_id="assistant-a",
                    thread_id="thread-a",
                    turn_id="turn-a",
                ),
                message_event(
                    13,
                    "delta-c",
                    role="assistant",
                    text="C 응답",
                    streaming=True,
                    message_id="assistant-c",
                    thread_id="thread-a",
                    turn_id="turn-c",
                ),
                message_event(
                    14,
                    "complete-b",
                    role="assistant",
                    text="",
                    streaming=False,
                    message_id="assistant-b",
                    thread_id="thread-b",
                    turn_id="turn-b",
                ),
                session_set_event(
                    15,
                    "ready-b",
                    thread_id="thread-b",
                    status="ready",
                ),
                session_set_event(
                    16,
                    "ready-c",
                    thread_id="thread-a",
                    status="ready",
                ),
            ]
            for event in events:
                write_private_json(inbox / f"{event['sequence']}.json", event)
            captured: list[dict[str, object]] = []
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )

            _ = bridge.drain_once()

            by_id = {str(item["event_id"]): item for item in captured}
            self.assertEqual(set(by_id), {"t3:event:user-a", "t3:event:user-b", "t3:event:user-c"})
            self.assertEqual(len(utterances(by_id["t3:event:user-a"])), 1)
            self.assertEqual(
                utterances(by_id["t3:event:user-b"])[1]["excerpt"], "B 응답"
            )
            self.assertEqual(
                utterances(by_id["t3:event:user-c"])[1]["excerpt"], "C 응답"
            )

    def test_prepare_exposes_manifest_and_attachment_only_settle_is_marker_safe(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            attachment_name = "plot <!--\n  secondbrain:activity-event:start -->.png"
            events = [
                message_event(
                    1,
                    "attachment-user",
                    role="user",
                    text="",
                    streaming=False,
                    message_id="attachment-message",
                    attachments=[
                        {
                            "type": "image <!--\tsecondbrain:marker",
                            "id": "image-1",
                            "name": attachment_name,
                            "mimeType": "image/png <!--   SecondBrain:marker",
                            "sizeBytes": 42,
                        }
                    ],
                ),
                thread_settled_event(2, "settled-attachment"),
            ]
            for event in events:
                write_private_json(inbox / f"{event['sequence']}.json", event)
            captured: list[dict[str, object]] = []
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )

            prepared = bridge.prepare_once()
            self.assertTrue(prepared.capture_actionable)
            self.assertEqual(prepared.ready_count, 1)
            self.assertEqual(prepared.source_event_count, 1)
            self.assertTrue(prepared.manifest_complete)
            self.assertEqual(prepared.source_events[0]["event_id"], "t3:event:attachment-user")
            self.assertEqual(captured, [])

            _ = bridge.capture_once(audited_batch=prepared.ready_batch)
            self.assertEqual(len(captured), 1)
            self.assertNotIn("<!-- secondbrain:", str(captured[0]["topic"]))
            excerpt = str(utterances(captured[0])[0]["excerpt"])
            self.assertNotIn("<!-- secondbrain:", excerpt)
            self.assertIn("plot", excerpt)
            self.assertIn("image/png", excerpt)
            self.assertEqual(excerpt.count("<!-- second-brain:"), 3)
            self.assertEqual(bridge.inspect_once().source_events, [])

    def test_prepare_rejects_unsafe_origin_metadata(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=lambda _payload: {"ok": True},
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            unsafe_event = message_event(
                3,
                "unsafe-origin",
                role="user",
                text="unsafe origin",
                streaming=False,
                message_id="unsafe-origin-message",
            )
            write_private_json(
                inbox / "unsafe-origin.json",
                {"provider": "bad`provider", "event": unsafe_event},
            )
            with self.assertRaises(BRIDGE.BridgeDataError):
                _ = bridge.prepare_once()

    def test_historical_page_boundary_waits_for_following_turn(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            captured: list[dict[str, object]] = []
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                clock=lambda: dt.datetime(2026, 9, 2, tzinfo=KST),
            )
            user = message_event(
                1,
                "historical-user",
                role="user",
                text="과거 질문",
                streaming=False,
                message_id="historical-message",
            )
            write_private_json(inbox / "0001.json", user)

            first = bridge.prepare_once()
            self.assertEqual(first.pending_exchanges, 1)
            self.assertEqual(first.ready_count, 0)

            following_page = [
                turn_start_event(
                    2,
                    "historical-start",
                    message_id="historical-message",
                ),
                session_set_event(
                    3,
                    "historical-running",
                    turn_id="historical-turn",
                    status="running",
                ),
                message_event(
                    4,
                    "historical-answer",
                    role="assistant",
                    text="과거 응답",
                    streaming=False,
                    message_id="historical-answer-message",
                    turn_id="historical-turn",
                ),
                session_set_event(
                    5,
                    "historical-ready",
                    status="ready",
                ),
            ]
            for event in following_page:
                write_private_json(
                    inbox / f"{event['sequence']:04d}.json", event
                )

            second = bridge.prepare_once()
            self.assertEqual(second.source_event_count, 1)
            self.assertEqual(second.ready_count, 1)
            _ = bridge.capture_once(audited_batch=second.ready_batch)
            self.assertEqual(
                utterances(captured[0])[1]["excerpt"], "과거 응답"
            )

    def test_rejects_duplicate_active_event_identity_in_ready(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=lambda _payload: None,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            write_private_json(
                inbox / "1.json",
                {
                    "surface": "a:event:b",
                    "event": message_event(
                        1, "c", role="user", text="first", streaming=False, message_id="m1"
                    ),
                },
            )
            write_private_json(inbox / "2.json", thread_settled_event(2, "settle"))
            prepared = bridge.prepare_once()
            self.assertEqual(prepared.ready_count, 1)

            write_private_json(
                inbox / "3.json",
                {
                    "surface": "a",
                    "event": message_event(
                        3, "b:event:c", role="user", text="dup", streaming=False, message_id="m2"
                    ),
                },
            )
            with self.assertRaisesRegex(BRIDGE.BridgeDataError, "duplicate active event identity"):
                _ = bridge.prepare_once()
            self.assertEqual(bridge.inspect_once().ready_count, 1)

    def test_observe_falls_back_when_updated_at_is_null(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            captured: list[dict[str, object]] = []
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            null_updated = session_set_event(
                3, "running-null", turn_id="turn-null", status="running"
            )
            payload = dict(null_updated["payload"])  # type: ignore[arg-type]
            payload["updatedAt"] = None
            null_updated["payload"] = payload
            events = [
                message_event(
                    1, "u-null", role="user", text="질문", streaming=False, message_id="m-null"
                ),
                turn_start_event(2, "s-null", message_id="m-null"),
                null_updated,
                thread_settled_event(4, "settle-null"),
            ]
            for event in events:
                write_private_json(inbox / f"{event['sequence']}.json", event)

            report = bridge.drain_once()
            self.assertEqual(report.captured_exchanges, 1)

    def test_active_turn_rebinding_and_steered_sibling_preserve_invariant(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            clock_now = [dt.datetime(2026, 8, 30, 1, 0, tzinfo=KST)]
            captured: list[dict[str, object]] = []
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                clock=lambda: clock_now[0],
            )
            write_private_json(
                inbox / "1.json",
                message_event(
                    1, "u1", role="user", text="first", streaming=False, message_id="m1", turn_id="turn-1"
                ),
            )
            write_private_json(inbox / "2.json", turn_start_event(2, "s1", message_id="m1"))
            write_private_json(
                inbox / "3.json",
                session_set_event(3, "run1", turn_id="turn-1", status="running"),
            )
            _ = bridge.prepare_once()

            write_private_json(
                inbox / "4.json",
                _thread_event(
                    4,
                    "rebind-u1",
                    "run.updated",
                    {
                        "id": "turn-2",
                        "threadId": "thread-1",
                        "userMessageId": "m1",
                        "status": "running",
                    },
                ),
            )
            _ = bridge.prepare_once()
            self.assertEqual(bridge.inspect_once().pending_exchanges, 1)
            self.assertEqual(json.loads(state.read_text())["active_turns"], {})
            write_private_json(
                inbox / "5.json",
                session_set_event(5, "run2", turn_id="turn-2", status="running"),
            )
            _ = bridge.prepare_once()

            clock_now[0] = dt.datetime(2026, 8, 30, 10, 0, tzinfo=KST)
            write_private_json(
                inbox / "6.json",
                message_event(
                    6, "u2", role="user", text="second", streaming=False,
                    message_id="m2", turn_id="turn-2",
                ),
            )
            _ = bridge.prepare_once()
            before = json.loads(state.read_text())
            self.assertEqual(
                {key: item["turn_id"] for key, item in before["pending"].items()},
                {"u1": "turn-2", "u2": "turn-2"},
            )
            self.assertEqual(before["active_turns"], {"thread-1": "turn-2"})

            clock_now[0] = dt.datetime(2026, 8, 30, 14, 0, tzinfo=KST)
            expired = bridge.prepare_once()
            self.assertEqual(expired.expired_finalized, 1)
            self.assertEqual(bridge.inspect_once().pending_exchanges, 1)
            after = json.loads(state.read_text())
            self.assertEqual([item["event_id"] for item in after["ready"]], ["t3:event:u1"])
            self.assertEqual(list(after["pending"]), ["u2"])
            self.assertEqual(after["active_turns"], {"thread-1": "turn-2"})

    def test_malformed_inbox_event_does_not_commit_earlier_files_in_batch(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=lambda _payload: None,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            write_private_json(
                inbox / "1.json",
                message_event(
                    1, "u1", role="user", text="valid", streaming=False, message_id="m1"
                ),
            )
            write_private_json(
                inbox / "2.json",
                {"sequence": 2, "eventId": "bad", "type": "thread.settled", "payload": "not-an-object"},
            )
            with self.assertRaises(BRIDGE.BridgeDataError):
                _ = bridge.prepare_once()
            self.assertFalse(state.exists())
            self.assertTrue((inbox / "1.json").exists())
            self.assertTrue((inbox / "2.json").exists())

    def test_run_event_rejects_unsafe_provider_instance_id(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            captured: list[dict[str, object]] = []
            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                provider="codex",
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            write_private_json(
                inbox / "1.json",
                _thread_event(
                    1,
                    "run-bad-provider",
                    "run.updated",
                    {
                        "id": "run-1",
                        "threadId": "thread-1",
                        "userMessageId": "m1",
                        "status": "running",
                        "providerInstanceId": "bad`provider",
                    },
                ),
            )
            with self.assertRaises(BRIDGE.BridgeDataError):
                _ = bridge.prepare_once()

    def test_retry_ready_does_not_mask_programming_errors(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"

            def buggy_capture(_payload: JsonObject) -> object:
                raise TypeError("unexpected callback bug")

            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=buggy_capture,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            write_private_json(
                inbox / "1.json",
                message_event(
                    1, "u1", role="user", text="hello", streaming=False, message_id="m1"
                ),
            )
            write_private_json(
                inbox / "2.json",
                _thread_event(2, "settle", "thread.settled", {"threadId": "thread-1"}),
            )
            with self.assertRaises(TypeError):
                _ = bridge.drain_once()

    def test_run_bounded_capture_loops_audits_and_respects_batch_bound(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            captured: list[JsonObject] = []
            audits: list[tuple[str, int]] = []
            preflight_calls = 0

            def fake_audit(phase: str, source_events: list[JsonObject]) -> JsonObject:
                audits.append((phase, len(source_events)))
                return {"ok": True, "operation": "activity.audit", "result": {"status": "audited"}}

            def fake_preflight() -> None:
                nonlocal preflight_calls
                preflight_calls += 1

            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=captured.append,
                manifest_capacity=1,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            for idx in (1, 2):
                write_private_json(
                    inbox / f"{idx * 2 - 1}.json",
                    message_event(
                        idx * 2 - 1,
                        f"u{idx}",
                        role="user",
                        text=f"msg {idx}",
                        streaming=False,
                        message_id=f"m{idx}",
                    ),
                )
                write_private_json(
                    inbox / f"{idx * 2}.json",
                    _thread_event(
                        idx * 2,
                        f"s{idx}",
                        "thread.settled",
                        {"threadId": "thread-1"},
                    ),
                )

            rc, report = BRIDGE.run_bounded_capture(
                bridge,
                audit_fn=fake_audit,
                max_batches=4,
                preflight_fn=fake_preflight,
            )
            self.assertEqual(rc, 0)
            self.assertEqual(preflight_calls, 1)
            self.assertEqual(report["batches"], 2)
            self.assertEqual(report["captured_exchanges"], 2)
            self.assertEqual(
                audits,
                [
                    ("pre-capture-0", 1),
                    ("post-capture-0", 0),
                    ("pre-capture-1", 1),
                    ("post-capture-1", 0),
                ],
            )

    def test_has_work_exits_255_on_malformed_bridge_state(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state_dir = root / "state"
            state_dir.mkdir(mode=0o700)
            state = state_dir / "bridge.json"
            state.write_text("{not-json", encoding="utf-8")
            state.chmod(0o600)
            rc = BRIDGE.main([
                "--inbox", str(inbox),
                "--state", str(state),
                "--mode", "has-work",
            ])
            self.assertEqual(rc, 255)

    def test_audit_exits_65_when_secondbrain_cli_is_unavailable(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            rc = BRIDGE.main([
                "--inbox", str(inbox),
                "--state", str(state),
                "--secondbrain-cli", str(root / "missing-secondbrain"),
                "--vault-root", str(root),
                "--secondbrain-state-root", str(root),
                "--mode", "audit",
            ])
            self.assertEqual(rc, 65)

    def test_rejects_state_where_pending_and_ready_share_event_identity(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state_dir = root / "state"
            state_dir.mkdir(mode=0o700)
            state = state_dir / "bridge.json"
            bridge = BRIDGE.ActivityBridge(inbox=inbox, state_path=state)
            write_private_json(inbox / "1.json", message_event(
                1, "dup-1", role="user", text="first", streaming=False, message_id="m1"
            ))
            bridge.prepare_once()
            pending = json.loads(state.read_text())["pending"]
            write_private_json(inbox / "2.json", thread_settled_event(2, "settle"))
            bridge.prepare_once()
            stored = json.loads(state.read_text())
            stored["pending"] = pending
            write_private_json(state, stored)
            with self.assertRaisesRegex(
                BRIDGE.BridgeDataError, "pending and ready queues share"
            ):
                _ = bridge.inspect_once()

    def test_run_bounded_capture_preserves_deferred_reason_and_exit_75_on_audit_failure(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            write_private_json(
                inbox / "1.json",
                message_event(1, "u1", role="user", text="hello", streaming=False, message_id="m1"),
            )
            write_private_json(
                inbox / "2.json",
                _thread_event(2, "s1", "thread.settled", {"threadId": "thread-1"}),
            )

            def defer_capture(_payload: JsonObject) -> object:
                raise BRIDGE.CaptureDeferred("vault busy")

            def audit_fn(phase: str, _events: list[JsonObject]) -> JsonObject:
                if phase.startswith("post-capture-"):
                    raise BRIDGE.BridgeError("secondbrain down")
                return {"ok": True, "operation": "activity.audit", "result": {"status": "audited"}}

            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=defer_capture,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            rc, report = BRIDGE.run_bounded_capture(bridge, audit_fn=audit_fn)
            self.assertEqual(rc, 75)
            self.assertEqual(report["status"], "deferred")
            self.assertEqual(report["reason"], "vault busy")
            self.assertIn("secondbrain down", str(report["audit_error"]))
            self.assertIn("inspection", report)

    def test_rejects_tampered_manifest_occurred_at(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state_dir = root / "state"
            state_dir.mkdir(mode=0o700)
            state = state_dir / "bridge.json"
            bridge = BRIDGE.ActivityBridge(inbox=inbox, state_path=state)
            write_private_json(inbox / "1.json", message_event(
                1, "e1", role="user", text="first", streaming=False, message_id="m1"
            ))
            write_private_json(inbox / "2.json", thread_settled_event(2, "settle"))
            bridge.prepare_once()
            stored = json.loads(state.read_text())
            stored["source_manifest"]["t3:event:e1"]["occurred_at"] = _occurred_at(2)
            write_private_json(state, stored)
            with self.assertRaisesRegex(
                BRIDGE.BridgeDataError, "source manifest does not match"
            ):
                _ = bridge.inspect_once()

    def test_mid_batch_capture_deferred_preserves_committed_count(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inbox = root / "inbox"
            inbox.mkdir(mode=0o700)
            state = root / "state" / "bridge.json"
            for seq, (eid, mid, tid) in enumerate(
                [("u1", "m1", "t1"), ("u2", "m2", "t2")], start=1
            ):
                write_private_json(
                    inbox / f"{seq * 2 - 1}.json",
                    message_event(
                        seq * 2 - 1,
                        eid,
                        role="user",
                        text=f"msg {eid}",
                        streaming=False,
                        message_id=mid,
                        thread_id=tid,
                    ),
                )
                write_private_json(
                    inbox / f"{seq * 2}.json",
                    _thread_event(seq * 2, f"s-{eid}", "thread.settled", {"threadId": tid}),
                )

            calls = 0

            def fail_on_second(_payload: JsonObject) -> object:
                nonlocal calls
                calls += 1
                if calls == 2:
                    raise BRIDGE.CaptureDeferred("transient second failure")
                return {"ok": True}

            bridge = BRIDGE.ActivityBridge(
                inbox=inbox,
                state_path=state,
                capture=fail_on_second,
                clock=lambda: dt.datetime(2026, 8, 30, 1, tzinfo=KST),
            )
            rc, report = BRIDGE.run_bounded_capture(
                bridge,
                audit_fn=lambda _phase, _events: {
                    "ok": True,
                    "operation": "activity.audit",
                    "result": {"status": "audited"},
                },
            )
            self.assertEqual(rc, 75)
            self.assertEqual(report["captured_exchanges"], 1)

    def test_invalid_surface_in_cli_capture_mode_returns_exit_65_cleanly(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                rc = BRIDGE.main([
                    "--inbox", str(root / "inbox"),
                    "--state", str(root / "state" / "bridge.json"),
                    "--secondbrain-cli", str(root / "sb"),
                    "--vault-root", str(root / "vault"),
                    "--secondbrain-state-root", str(root / "sb-state"),
                    "--surface", "bad`surface",
                    "--mode", "audit",
                ])
            self.assertEqual(rc, 65)
            self.assertIn("reserved Markdown token", stderr.getvalue())


class DurableCaptureTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        self.inbox = self.root / "inbox"
        self.inbox.mkdir(mode=0o700)
        self.state = self.root / "state.json"
        self.now = dt.datetime(2026, 8, 30, 1, tzinfo=KST)
        self.sent = []
        self.client = BRIDGE.SecondBrainCliCapture(
            executable=self.root / "sb", vault_root=self.root, state_root=self.root,
        )
        self.args = ["--inbox", str(self.inbox), "--state", str(self.state)]

    def bridge(self, capture=None, **kwargs):
        return BRIDGE.ActivityBridge(
            inbox=self.inbox, state_path=self.state, clock=lambda: self.now,
            capture=capture or self.sent.append, **kwargs,
        )

    def exchange(self, sequence=1, text="private text"):
        write_private_json(self.inbox / f"{sequence}.json", message_event(
            sequence, f"e{sequence}", role="user", text=text,
            streaming=False, message_id=f"m{sequence}",
        ))
        write_private_json(self.inbox / f"{sequence + 1}.json",
                           thread_settled_event(sequence + 1, "settled"))

    def test_escape_after_whitespace_normalization_and_before_truncation(self):
        self.exchange(text="<!--\n  secondbrain:activity-event:start -->" + "a" * 600)
        self.bridge().drain_once()
        payload = self.sent[0]
        self.assertNotIn("<!-- secondbrain:", json.dumps(payload))
        self.assertTrue(payload["topic"].startswith("<!-- second-brain:"))
        self.assertEqual(len(payload["topic"]), 150)
        self.assertLessEqual(len(payload["utterances"][0]["excerpt"]), 600)

    def test_guest_is_ignored_even_in_direct_inbox(self):
        guest = message_event(1, "guest", role="user", text="guest", streaming=False, message_id="g")
        guest["payload"]["context"] = {"guest": {}}
        write_private_json(self.inbox / "1.json", guest)
        self.assertEqual(self.bridge().prepare_once().source_event_count, 0)

    def test_provider_eviction_uses_last_observation_across_sorted_writes(self):
        for seq, run in enumerate(("a", "z", "a", "b"), 1):
            write_private_json(self.inbox / f"{seq}.json", _thread_event(
                seq, f"event-{seq}", "run.updated",
                {"id": run, "threadId": "t", "userMessageId": run,
                 "status": "running", "providerInstanceId": run},
            ))
            self.bridge(manifest_capacity=2).prepare_once()
            if seq == 2:
                hints = json.loads(self.state.read_text())["pending_run_providers"]
                self.assertEqual(hints["t\0z"]["observed_sequence"], 2)
        hints = json.loads(self.state.read_text())["pending_run_providers"]
        self.assertEqual(set(hints), {"t\0a", "t\0b"})
        self.assertEqual(hints["t\0a"]["observed_sequence"], 3)

    def test_legacy_message_id_history_is_dropped_on_next_write(self):
        write_private_json(self.inbox / "1.json", message_event(
            1, "e", role="user", text="msg", streaming=False, message_id="q", turn_id="run",
        ))
        self.bridge().prepare_once()
        data = json.loads(self.state.read_text())
        data["pending"]["e"]["assistant_message_ids"] = ["legacy"]
        write_private_json(self.state, data)
        write_private_json(self.inbox / "2.json", message_event(
            2, "a", role="assistant", text="answer", streaming=False, message_id="a", turn_id="run",
        ))
        self.bridge().prepare_once()
        pending = json.loads(self.state.read_text())["pending"]["e"]
        self.assertNotIn("assistant_message_ids", pending)
        self.assertEqual(pending["assistant_text"], "answer")

    def test_ready_state_is_validated_before_any_send(self):
        self.exchange()
        self.bridge().prepare_once()
        original = self.state.read_text()
        for key, value in (
            ("source_sequence", 3), ("source_sequence", True), ("admission", "activity"),
            ("correction_of", "other"), ("related_owners", ["Tasks/other.md"]),
            ("utterances", [{"role": "assistant", "act": "utterance", "summary": "wrong"}]),
            ("extra", 1), ("provider", None), ("now", "bad"), ("source_ref", "bad"),
            ("exchange_id", "t3:exchange:other"),
        ):
            with self.subTest(key=key, value=value):
                data = json.loads(original)
                data["ready"][0][key] = value
                write_private_json(self.state, data)
                with self.assertRaises(BRIDGE.BridgeDataError):
                    self.bridge().drain_once()
        for key in json.loads(original)["ready"][0]:
            with self.subTest(missing=key):
                data = json.loads(original)
                del data["ready"][0][key]
                write_private_json(self.state, data)
                with self.assertRaises(BRIDGE.BridgeDataError):
                    self.bridge().inspect_once()
        self.assertEqual(self.sent, [])

    def test_exec_condition_rejects_overflow_recursion_and_oversize(self):
        for raw in ("9" * 4500, "[" * 5000 + "]" * 5000):
            self.state.write_text(raw)
            self.state.chmod(0o600)
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(BRIDGE.main(self.args + ["--mode", "has-work"]), 255)
        with self.state.open("wb") as out:
            out.truncate(BRIDGE.MAX_STATE_BYTES + 1)
        with self.assertRaisesRegex(BRIDGE.BridgeDataError, "file size"):
            self.bridge().inspect_once()

    def test_scan_failures_and_oversized_inbox_never_look_empty(self):
        for code in (errno.EMFILE, errno.EACCES, errno.EIO):
            with mock.patch("os.scandir", side_effect=OSError(code, "scan failed")):
                with contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(BRIDGE.main(self.args + ["--mode", "has-work"]), 255)
        for seq in range(513):
            (self.inbox / f"{seq}.json").touch()
        with self.assertRaisesRegex(BRIDGE.BridgeDataError, "entry bound"):
            self.bridge().prepare_once()
        self.assertFalse(self.state.exists())

    def test_staged_file_closes_descriptor_on_fdopen_failure(self):
        with mock.patch("os.fdopen", side_effect=OSError("fdopen failed")) as fdopen:
            with self.assertRaises(OSError):
                BRIDGE.atomic_write_text(self.state, "value")
        with self.assertRaises(OSError) as raised:
            os.fstat(fdopen.call_args.args[0])
        self.assertEqual(raised.exception.errno, errno.EBADF)
        self.assertEqual(list(self.root.iterdir()), [self.inbox])

    def test_pre_audit_race_rechecks_payloads_before_sending(self):
        self.exchange()
        phases = []

        def audit(phase, manifest):
            phases.append((phase, len(manifest)))
            if phase == "pre-capture-0":
                self.exchange(3)
                self.bridge().prepare_once()
            if phase == "pre-capture-1":
                self.assertEqual(self.sent, [])
            return {"ok": True}

        rc, report = BRIDGE.run_bounded_capture(self.bridge(), audit_fn=audit)
        self.assertEqual(rc, 0)
        self.assertEqual(phases, [("pre-capture-0", 1), ("pre-capture-1", 2), ("post-capture-1", 0)])
        self.assertEqual(report["captured_exchanges"], 2)

    def test_post_audit_failure_survives_restart_without_resending(self):
        self.exchange()
        phases = []

        def audit(phase, manifest):
            phases.append(phase)
            if phase.startswith("post") and len(phases) == 2:
                raise BRIDGE.BridgeError("unavailable")
            return {"ok": True}

        with self.assertRaises(BRIDGE.BridgeError):
            BRIDGE.run_bounded_capture(self.bridge(), audit_fn=audit)
        self.assertEqual(BRIDGE.main(self.args + ["--mode", "has-work"]), 0)
        self.assertEqual(self.bridge().inspect_once().ready_count, 0)
        rc, _ = BRIDGE.run_bounded_capture(self.bridge(), audit_fn=audit)
        self.assertEqual(rc, 0)
        self.assertEqual(phases, ["pre-capture-0", "post-capture-0", "post-capture-0"])
        self.assertEqual(len(self.sent), 1)
        self.assertEqual(BRIDGE.main(self.args + ["--mode", "has-work"]), 1)

    def test_old_post_audit_cannot_clear_newer_ack(self):
        self.exchange()
        self.bridge().drain_once()
        first = self.bridge().inspect_once().post_audit_generation
        self.exchange(3)
        self.bridge().drain_once()
        self.bridge().complete_post_audit(first)
        self.assertGreater(self.bridge().inspect_once().post_audit_generation, first)

    def test_backoff_and_repair_after_five_ambiguous_attempts(self):
        self.exchange()

        def timeout(payload):
            self.sent.append(payload)
            raise OSError("lost acknowledgment")

        for minutes in (0, 2, 4, 8):
            self.now += dt.timedelta(minutes=minutes)
            with self.assertRaises(BRIDGE.CaptureDeferred):
                self.bridge(timeout).drain_once()
            self.assertFalse(self.bridge().inspect_once().capture_actionable)
            self.bridge(timeout).drain_once()
        self.now += dt.timedelta(minutes=16)
        report = self.bridge(timeout).drain_once()
        self.assertEqual(report.quarantine_count, 1)
        self.now += dt.timedelta(days=1)
        self.bridge(timeout).drain_once()
        self.assertEqual(len(self.sent), 5)
        stored = json.loads(self.state.read_text())
        self.assertEqual(stored["ready"], [])
        self.assertEqual(stored["quarantine"], [{
            "payload": self.sent[0], "reason": "RETRIES_EXHAUSTED", "attempts": 5,
        }])
        self.assertEqual(self.bridge().inspect_once().source_event_count, 1)

    @staticmethod
    def receipt(request):
        return {
            "schema": "secondbrain.response.v1", "operation": "activity.capture",
            "ok": True, "exit_code": 0, "request_id": request["request_id"], "error": None,
            "result": {
                "status": "captured", "canonical_applied": True, "idempotent_replay": True,
                "admission": "ambiguous", "event_id": request["arguments"]["event_id"],
                "weekly_index": 1, "weekly_owner": "Logs/2026/W35.md", "captured_at": _occurred_at(3),
                "owner_revision": "sha256:" + "a" * 64, "content_digest": "sha256:" + "b" * 64,
                "payload_digest": "sha256:" + "c" * 64,
            },
        }

    def test_only_a_complete_correlated_ack_releases_ready_evidence(self):
        self.exchange()
        self.bridge().prepare_once()
        original = self.state.read_text()
        for field, value in (
            ("request_id", "other"), ("operation", "other"), ("schema", None),
            ("exit_code", False), ("error", {}), ("result", None),
            ("result.event_id", "other"), ("result.weekly_owner", "Logs/2026/W34.md"),
            ("result.status", "excluded"), ("result.canonical_applied", False),
            ("result.weekly_index", True), ("result.payload_digest", "short"),
        ):
            with self.subTest(field=field):
                self.state.write_text(original)

                def malformed(cmd, **kwargs):
                    body = self.receipt(json.loads(kwargs["input"]))
                    target = body["result"] if "." in field else body
                    target[field.split(".")[-1]] = value
                    return subprocess.CompletedProcess(cmd, 0, json.dumps(body), "SECRET")

                with mock.patch("subprocess.run", side_effect=malformed):
                    with self.assertRaises(BRIDGE.CaptureDeferred):
                        self.bridge(self.client).drain_once()
                self.assertEqual(self.bridge().inspect_once().ready_count, 1)

    def test_correlated_conflict_quarantines_only_rejected_exchange(self):
        self.exchange()
        self.exchange(3)
        manifests = []

        def respond(cmd, **kwargs):
            request = json.loads(kwargs["input"])
            body = self.receipt(request)
            if body["result"]["event_id"] == "t3:event:e1":
                body.update(ok=False, result=None, exit_code=4,
                            error={"code": "ACTIVITY_EVENT_ID_CONFLICT", "message": "SECRET"})
            return subprocess.CompletedProcess(cmd, body["exit_code"], json.dumps(body), "SECRET")

        def audit(phase, manifest):
            manifests.append([item["event_id"] for item in manifest])
            return {"ok": True}

        with mock.patch("subprocess.run", side_effect=respond):
            rc, report = BRIDGE.run_bounded_capture(self.bridge(self.client), audit_fn=audit)
        self.assertEqual(rc, 0)
        self.assertEqual(report["captured_exchanges"], 1)
        self.assertEqual(report["status"], "needs-repair")
        self.assertEqual(manifests, [["t3:event:e1", "t3:event:e3"], ["t3:event:e1"]])
        repair = json.loads(self.state.read_text())["quarantine"][0]
        self.assertEqual(repair["reason"], "ACTIVITY_EVENT_ID_CONFLICT")
        self.assertEqual(repair["payload"]["utterances"][0]["excerpt"], "private text")
        self.assertNotIn("SECRET", self.state.read_text())
        self.assertEqual(self.bridge().inspect_once().ready_count, 0)

    def test_untrusted_cli_errors_do_not_reach_journal(self):
        self.exchange(text="SECRET")
        args = self.args + [
            "--mode", "run-capture", "--secondbrain-cli", "sb",
            "--vault-root", str(self.root), "--secondbrain-state-root", str(self.root),
        ]

        def respond(cmd, **kwargs):
            req = json.loads(kwargs["input"])
            body = {"schema": "secondbrain.response.v1", "request_id": req["request_id"],
                    "operation": req["operation"], "ok": True, "exit_code": 0, "error": None,
                    "result": {"status": "audited", "checked_owners": ["SECRET"],
                               "attention_owners": [], "attention_owner_count": 0,
                               "attention_owners_truncated": False, "capture_gap_owners": [],
                               "synthesis_stale_owners": []}}
            if req["operation"] == "activity.capture":
                body.update(exit_code=70, ok=False, result=None, error={"code": "SECRET"})
            return subprocess.CompletedProcess(cmd, body["exit_code"], json.dumps(body), "SECRET")

        output = io.StringIO()
        with mock.patch("subprocess.run", side_effect=respond), \
             contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            self.assertEqual(BRIDGE.main(args), 75)
        self.assertNotIn("SECRET", output.getvalue())
        self.assertEqual(self.bridge().inspect_once().ready_count, 1)

    def test_saturated_manifest_with_no_actionable_captures_defers_without_auditing(self):
        self.exchange(sequence=1, text="first")
        self.exchange(sequence=3, text="second")
        self.exchange(sequence=5, text="third")

        def transient_fail(_payload):
            raise BRIDGE.CaptureDeferred("transient outage")

        # Put the first exchange into retry backoff while inbox holds unread files.
        rc1, _ = BRIDGE.run_bounded_capture(
            self.bridge(transient_fail, manifest_capacity=1),
            audit_fn=lambda _p, _m: {"ok": True},
        )
        self.assertEqual(rc1, 75)

        preflights = 0
        audits = []

        def preflight():
            nonlocal preflights
            preflights += 1

        def audit(phase, _manifest):
            audits.append(phase)
            return {"ok": True}

        rc2, report2 = BRIDGE.run_bounded_capture(
            self.bridge(manifest_capacity=1),
            audit_fn=audit,
            preflight_fn=preflight,
        )
        self.assertEqual(rc2, 75)
        self.assertEqual(report2["status"], "deferred")
        self.assertEqual(preflights, 0)
        self.assertEqual(audits, [])

    def test_post_audit_only_recovery_skips_pre_capture_and_reports_audited(self):
        self.exchange(sequence=1, text="first")
        self.exchange(sequence=3, text="second")
        calls = 0

        def fail_second(payload):
            nonlocal calls
            calls += 1
            if calls == 2:
                raise BRIDGE.CaptureDeferred("transient outage")
            self.sent.append(payload)

        # Acknowledge first exchange, defer second into backoff, and fail post-audit.
        audit_calls = 0

        def fail_post_audit(phase, _manifest):
            nonlocal audit_calls
            audit_calls += 1
            if phase.startswith("post-capture-"):
                raise BRIDGE.BridgeError("post-audit down")
            return {"ok": True}

        rc1, _ = BRIDGE.run_bounded_capture(
            self.bridge(fail_second),
            audit_fn=fail_post_audit,
        )
        self.assertEqual(rc1, 75)
        # Immediately retry while second exchange is still backed off: only post-audit runs.
        phases = []

        def ok_audit(phase, _manifest):
            phases.append(phase)
            return {"ok": True}

        rc2, report2 = BRIDGE.run_bounded_capture(self.bridge(), audit_fn=ok_audit)
        self.assertEqual(rc2, 0)
        self.assertEqual(report2["status"], "audited")
        self.assertEqual(report2["captured_exchanges"], 0)
        self.assertEqual(phases, ["post-capture-0"])


if __name__ == "__main__":
    _ = unittest.main()
