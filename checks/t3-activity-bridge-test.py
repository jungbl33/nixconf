#!/usr/bin/env python3
"""Focused replay and reconstruction checks for the T3 activity bridge."""

from __future__ import annotations

import datetime as dt
import fcntl
import importlib.util
import json
import os
import sys
import tempfile
import unittest
from collections.abc import Callable
from pathlib import Path
from typing import Protocol, cast
from zoneinfo import ZoneInfo


JsonObject = dict[str, object]


class RunReportLike(Protocol):
    processed_files: int
    captured_exchanges: int


class InspectionReportLike(Protocol):
    source_events: list[JsonObject]
    source_event_count: int
    pending_exchanges: int
    manifest_complete: bool
    more_input: bool
    ready_count: int
    capture_actionable: bool
    raw_inbox_events: int


class ActivityBridgeLike(Protocol):
    def drain_once(self) -> RunReportLike: ...

    def prepare_once(self) -> InspectionReportLike: ...

    def capture_once(self) -> RunReportLike: ...

    def inspect_once(self) -> InspectionReportLike: ...


class ActivityBridgeFactory(Protocol):
    def __call__(
        self,
        *,
        inbox: Path,
        state_path: Path,
        capture: Callable[[JsonObject], object],
        surface: str = "t3",
        provider: str = "codex",
        clock: Callable[[], dt.datetime],
    ) -> ActivityBridgeLike: ...


class BridgeModule(Protocol):
    ActivityBridge: ActivityBridgeFactory
    CaptureDeferred: type[Exception]
    BridgeDataError: type[Exception]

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
BRIDGE_MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = BRIDGE_MODULE
SPEC.loader.exec_module(BRIDGE_MODULE)
BRIDGE = cast(BridgeModule, cast(object, BRIDGE_MODULE))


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
    created_at = (
        dt.datetime(2026, 8, 30, tzinfo=KST) + dt.timedelta(minutes=sequence)
    ).isoformat()
    return {
        "sequence": sequence,
        "eventId": event_id,
        "aggregateKind": "thread",
        "aggregateId": thread_id,
        "occurredAt": created_at,
        "type": "thread.message-sent",
        "payload": {
            "threadId": thread_id,
            "messageId": message_id,
            "role": role,
            "text": text,
            "turnId": turn_id if role == "assistant" else None,
            "streaming": streaming,
            "createdAt": created_at,
            "updatedAt": created_at,
            **({"attachments": attachments} if attachments is not None else {}),
        },
    }


def lifecycle_event(
    sequence: int,
    event_id: str,
    event_type: str,
    *,
    thread_id: str = "thread-1",
    message_id: str | None = None,
    turn_id: str | None = None,
    status: str | None = None,
    provider_name: str = "codex",
) -> dict[str, object]:
    occurred_at = (
        dt.datetime(2026, 8, 30, tzinfo=KST) + dt.timedelta(minutes=sequence)
    ).isoformat()
    payload: dict[str, object] = {"threadId": thread_id}
    if event_type == "thread.turn-start-requested":
        if message_id is None:
            raise ValueError("turn start requires message_id")
        payload.update({"messageId": message_id, "createdAt": occurred_at})
    elif event_type == "thread.session-set":
        if status is None:
            raise ValueError("session event requires status")
        payload["session"] = {
            "threadId": thread_id,
            "status": status,
            "providerName": provider_name,
            "activeTurnId": turn_id,
            "updatedAt": occurred_at,
        }
    elif event_type == "thread.turn-interrupt-requested":
        payload.update({"turnId": turn_id, "createdAt": occurred_at})
    elif event_type == "thread.settled":
        payload.update({"settledAt": occurred_at, "updatedAt": occurred_at})
    else:
        raise ValueError(f"unsupported lifecycle event {event_type}")
    return {
        "sequence": sequence,
        "eventId": event_id,
        "aggregateKind": "thread",
        "aggregateId": thread_id,
        "occurredAt": occurred_at,
        "type": event_type,
        "payload": payload,
    }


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
                lifecycle_event(
                    2,
                    "event-start-report",
                    "thread.turn-start-requested",
                    message_id="message-user-report",
                ),
                lifecycle_event(
                    3,
                    "event-running-report",
                    "thread.session-set",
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
                lifecycle_event(
                    5,
                    "event-ready-report",
                    "thread.session-set",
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
            self.assertIn("완료", str(captured_utterances[0]["summary"]))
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
                lifecycle_event(
                    2,
                    "event-start",
                    "thread.turn-start-requested",
                    message_id="message-user",
                ),
                lifecycle_event(
                    3,
                    "event-running",
                    "thread.session-set",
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
                lifecycle_event(
                    7,
                    "event-ready",
                    "thread.session-set",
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
                lifecycle_event(
                    2,
                    "start-a",
                    "thread.turn-start-requested",
                    thread_id="thread-a",
                    message_id="message-a",
                ),
                lifecycle_event(
                    3,
                    "running-a",
                    "thread.session-set",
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
                lifecycle_event(
                    5,
                    "start-b",
                    "thread.turn-start-requested",
                    thread_id="thread-b",
                    message_id="message-b",
                ),
                lifecycle_event(
                    6,
                    "running-b",
                    "thread.session-set",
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
                lifecycle_event(
                    9,
                    "start-c",
                    "thread.turn-start-requested",
                    thread_id="thread-a",
                    message_id="message-c",
                ),
                lifecycle_event(
                    10,
                    "interrupt-a",
                    "thread.turn-interrupt-requested",
                    thread_id="thread-a",
                    turn_id="turn-a",
                ),
                lifecycle_event(
                    11,
                    "running-c",
                    "thread.session-set",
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
                lifecycle_event(
                    15,
                    "ready-b",
                    "thread.session-set",
                    thread_id="thread-b",
                    status="ready",
                ),
                lifecycle_event(
                    16,
                    "ready-c",
                    "thread.session-set",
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
            attachment_name = "plot <!-- secondbrain:activity-event:start -->.png"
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
                            "type": "image",
                            "id": "image-1",
                            "name": attachment_name,
                            "mimeType": "image/png",
                            "sizeBytes": 42,
                        }
                    ],
                ),
                lifecycle_event(
                    2,
                    "settled-attachment",
                    "thread.settled",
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

            prepared = bridge.prepare_once()
            self.assertTrue(prepared.capture_actionable)
            self.assertEqual(prepared.ready_count, 1)
            self.assertEqual(prepared.source_event_count, 1)
            self.assertTrue(prepared.manifest_complete)
            self.assertEqual(prepared.source_events[0]["event_id"], "t3:event:attachment-user")
            self.assertEqual(captured, [])

            _ = bridge.capture_once()
            self.assertEqual(len(captured), 1)
            self.assertNotIn("<!-- secondbrain:", str(captured[0]["topic"]))
            excerpt = str(utterances(captured[0])[0]["excerpt"])
            self.assertIn("plot <!-- second-brain:", excerpt)
            self.assertIn("image/png", excerpt)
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
                lifecycle_event(
                    2,
                    "historical-start",
                    "thread.turn-start-requested",
                    message_id="historical-message",
                ),
                lifecycle_event(
                    3,
                    "historical-running",
                    "thread.session-set",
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
                lifecycle_event(
                    5,
                    "historical-ready",
                    "thread.session-set",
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
            _ = bridge.capture_once()
            self.assertEqual(
                utterances(captured[0])[1]["excerpt"], "과거 응답"
            )


if __name__ == "__main__":
    _ = unittest.main()
