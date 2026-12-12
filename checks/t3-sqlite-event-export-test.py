#!/usr/bin/env python3
"""Read-only transport and V1-to-V2 activity replay checks."""

from __future__ import annotations

import contextlib
import datetime as dt
import errno
import hashlib
import importlib.util
import json
import os
import sqlite3
import sys
import tempfile
import unittest
from collections.abc import Callable
from pathlib import Path
from typing import Protocol, cast
from unittest import mock


JsonObject = dict[str, object]


class ExportReportLike(Protocol):
    """Fields inspected from one export run."""

    through_sequence: int
    snapshot_high_water: int
    exported_events: int
    more_events: bool


class ExporterModule(Protocol):
    """Dynamically loaded adapter surface."""

    ExportDeferredError: type[Exception]
    ExportError: type[Exception]
    export_events: Callable[..., ExportReportLike]


EXPORTER_PATH = Path(
    os.environ.get(
        "T3_SQLITE_EVENT_EXPORTER",
        Path(__file__).resolve().parents[1]
        / "hosts"
        / "orion"
        / "activity-capture"
        / "t3-sqlite-event-export.py",
    )
)
SPEC = importlib.util.spec_from_file_location(
    "t3_sqlite_event_export", EXPORTER_PATH
)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError(f"cannot load exporter module from {EXPORTER_PATH}")
EXPORTER_MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = EXPORTER_MODULE
SPEC.loader.exec_module(EXPORTER_MODULE)
EXPORTER = cast(ExporterModule, cast(object, EXPORTER_MODULE))

BRIDGE_SPEC = importlib.util.spec_from_file_location(
    "t3_activity_bridge",
    os.environ.get("T3_ACTIVITY_BRIDGE", EXPORTER_PATH.with_name("t3-activity-bridge.py")),
)
if BRIDGE_SPEC is None or BRIDGE_SPEC.loader is None:
    raise RuntimeError("cannot load activity bridge")
BRIDGE = importlib.util.module_from_spec(BRIDGE_SPEC)
sys.modules[BRIDGE_SPEC.name] = BRIDGE
BRIDGE_SPEC.loader.exec_module(BRIDGE)

SCHEMA = """
CREATE TABLE orchestration_events (
  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
  event_id TEXT NOT NULL UNIQUE,
  aggregate_kind TEXT NOT NULL,
  stream_id TEXT NOT NULL,
  stream_version INTEGER NOT NULL,
  event_type TEXT NOT NULL,
  occurred_at TEXT NOT NULL,
  command_id TEXT,
  causation_event_id TEXT,
  correlation_id TEXT,
  actor_kind TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  metadata_json TEXT NOT NULL
)
"""
UTC = dt.timezone.utc


def _timestamp(sequence: int) -> str:
    return (
        dt.datetime(2026, 9, 1, 3, 0, tzinfo=UTC)
        + dt.timedelta(seconds=sequence)
    ).isoformat()


def _digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _load(path: Path) -> JsonObject:
    value = cast(object, json.loads(path.read_text(encoding="utf-8")))
    if not isinstance(value, dict):
        raise AssertionError("expected a JSON object")
    return cast(JsonObject, value)


class SqliteEventExporterTests(unittest.TestCase):
    """Exercise the adapter's single positive transport contract."""

    def test_reads_wal_and_advances_one_bounded_replayable_page(self) -> None:
        """A live WAL remains unchanged while one-page progress is durable."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            root.chmod(0o700)
            database = root / "state.sqlite"
            runtime = root / "activity-capture"
            inbox = runtime / "inbox"
            runtime.mkdir(mode=0o700)
            inbox.mkdir(mode=0o700)
            state = runtime / "export-state.json"
            lock = runtime / "bridge-state.json.lock"
            connection = sqlite3.connect(database)
            try:
                journal_mode = cast(
                    object,
                    connection.execute("PRAGMA journal_mode = WAL").fetchone(),
                )
                wal_autocheckpoint = cast(
                    object,
                    connection.execute(
                        "PRAGMA wal_autocheckpoint = 0"
                    ).fetchone(),
                )
                if journal_mode is None or wal_autocheckpoint is None:
                    raise RuntimeError("could not configure the WAL fixture")
                _ = connection.execute(SCHEMA)

                def insert(
                    sequence: int,
                    event_type: str,
                    payload: JsonObject,
                    *,
                    aggregate_kind: str = "thread",
                ) -> None:
                    _ = connection.execute(
                        """
                        INSERT INTO orchestration_events (
                          sequence, event_id, aggregate_kind, stream_id,
                          stream_version, event_type, occurred_at, actor_kind,
                          payload_json, metadata_json
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            sequence,
                            f"event-{sequence}",
                            aggregate_kind,
                            "thread-1",
                            sequence,
                            event_type,
                            _timestamp(sequence),
                            "client",
                            json.dumps(payload, ensure_ascii=False),
                            "{}",
                        ),
                    )

                insert(
                    1,
                    "project.created",
                    {"projectId": "project-1"},
                    aggregate_kind="project",
                )
                attachments: list[JsonObject] = [
                    {
                        "type": "file",
                        "name": f"attachment-{index}.txt",
                        "mimeType": "text/plain",
                        "ignored": "not exported",
                    }
                    for index in range(10)
                ]
                insert(
                    2,
                    "thread.message-sent",
                    {
                        "threadId": "thread-1",
                        "messageId": "message-user",
                        "role": "user",
                        "text": "가" * 800,
                        "turnId": None,
                        "streaming": False,
                        "createdAt": _timestamp(2),
                        "updatedAt": _timestamp(2),
                        "attachments": attachments,
                    },
                )
                insert(
                    3,
                    "thread.message-sent",
                    {
                        "threadId": "thread-1",
                        "messageId": "message-assistant",
                        "role": "assistant",
                        "text": "응답",
                        "turnId": "turn-1",
                        "streaming": False,
                        "createdAt": _timestamp(3),
                        "updatedAt": _timestamp(3),
                    },
                )
                insert(
                    4,
                    "thread.settled",
                    {
                        "threadId": "thread-1",
                        "settledAt": _timestamp(4),
                        "updatedAt": _timestamp(4),
                    },
                )
                connection.commit()
                database.chmod(0o600)
                wal = database.with_name(database.name + "-wal")
                before = (_digest(database), _digest(wal))

                first = EXPORTER.export_events(
                    database=database,
                    inbox=inbox,
                    state_path=state,
                    lock_path=lock,
                    limit=2,
                )
                self.assertTrue(first.more_events)
                self.assertEqual(first.through_sequence, 3)
                self.assertEqual(first.exported_events, 2)
                envelope = _load(inbox / "00000000000000000002.json")
                event = cast(JsonObject, envelope["event"])
                self.assertEqual(
                    set(event),
                    {"sequence", "eventId", "occurredAt", "type", "payload"},
                )
                payload = cast(JsonObject, event["payload"])
                self.assertEqual(len(cast(str, payload["text"])), 600)
                projected = cast(list[JsonObject], payload["attachments"])
                self.assertEqual(len(projected), 8)
                self.assertEqual(payload["attachmentCount"], 10)
                self.assertEqual(
                    set(projected[0]), {"type", "name", "mimeType"}
                )
                self.assertEqual((_digest(database), _digest(wal)), before)

                with self.assertRaises(EXPORTER.ExportDeferredError):
                    _ = EXPORTER.export_events(
                        database=database,
                        inbox=inbox,
                        state_path=state,
                        lock_path=lock,
                        limit=2,
                    )
                for path in inbox.glob("*.json"):
                    path.unlink()

                second = EXPORTER.export_events(
                    database=database,
                    inbox=inbox,
                    state_path=state,
                    lock_path=lock,
                    limit=2,
                )
                self.assertFalse(second.more_events)
                self.assertEqual(second.through_sequence, 4)
                self.assertEqual(second.snapshot_high_water, 4)
            finally:
                connection.close()


class V2ActivityReplayTests(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.database = self.root / "statev2.sqlite"
        self.connection = sqlite3.connect(self.database)
        self.addCleanup(self.connection.close)
        self.connection.execute(SCHEMA)
        self.connection.execute(
            "CREATE INDEX idx_orch_events_stream_sequence "
            "ON orchestration_events(aggregate_kind, stream_id, sequence)"
        )
        self.database.chmod(0o600)
        self.inbox = self.root / "inbox"
        self.inbox.mkdir(mode=0o700)
        self.state = self.root / "export-state.json"
        self.bridge_state = self.root / "bridge-state.json"
        self.lock = self.root / "bridge-state.json.lock"
        self.sequence = 0
        self.captured = []
        self.now = dt.datetime(2026, 10, 22, tzinfo=UTC)

    def insert(self, event_type, payload, *, event_id=None, command_id=None):
        self.sequence += 1
        self.connection.execute(
            "INSERT INTO orchestration_events "
            "(event_id, aggregate_kind, stream_id, stream_version, event_type, "
            "occurred_at, actor_kind, payload_json, metadata_json, command_id) "
            "VALUES (?, 'thread', 'thread-1', ?, ?, ?, 'server', ?, '{}', ?)",
            (event_id or f"event-{self.sequence}", self.sequence, event_type,
             _timestamp(self.sequence), json.dumps(payload), command_id),
        )
        self.connection.commit()

    def message(self, message_id, role="user", run_id="run-1", **overrides):
        payload = {
            "id": message_id, "threadId": "thread-1", "runId": run_id,
            "nodeId": None, "role": role, "text": message_id,
            "createdBy": "user" if role == "user" else "agent",
            "creationSource": "web" if role == "user" else "provider",
            "streaming": False, "attachments": [],
            "createdAt": _timestamp(self.sequence + 1),
            "updatedAt": _timestamp(self.sequence + 1),
            **overrides,
        }
        self.insert("message.updated", payload)
        return payload

    def run_event(
        self,
        status,
        message_id="question",
        run_id="run-1",
        event_type="run.updated",
        provider_instance_id="codex-default",
        command_id=None,
    ):
        payload = {
            "id": run_id,
            "threadId": "thread-1",
            "userMessageId": message_id,
            "status": status,
            "modelSelection": {"ignored": "not exported"},
        }
        if provider_instance_id is not None:
            payload["providerInstanceId"] = provider_instance_id
        self.insert(event_type, payload, command_id=command_id)

    def export(self, limit=1):
        return EXPORTER.export_events(
            database=self.database, inbox=self.inbox, state_path=self.state,
            lock_path=self.lock, limit=limit,
        )

    def bridge(self, capture=None):
        return BRIDGE.ActivityBridge(
            inbox=self.inbox, state_path=self.bridge_state,
            capture=capture or self.captured.append,
            clock=lambda: self.now,
        )

    def drain(self):
        # Recreate both readers between single-event pages, like timer runs.
        for _ in range(100):
            report = self.export()
            bridge = self.bridge()
            prepared = bridge.prepare_once()
            bridge.capture_once(audited_batch=prepared.ready_batch)
            if not report.more_events:
                return
        self.fail("drain exceeded bound")

    def test_snapshots_and_replays_capture_one_exchange(self):
        self.run_event("preparing", message_id="question", run_id="run-1", event_type="run.created")
        question = self.message("question", run_id="run-1")
        self.insert("message.updated", question)
        self.message("answer", "assistant", run_id="run-1", text="par", streaming=True)
        self.message("answer", "assistant", run_id="run-1", text="partial", streaming=True)
        answer = self.message("answer", "assistant", run_id="run-1", text="complete answer")
        self.insert("message.updated", answer)
        self.run_event("completed", message_id="question", run_id="run-1")
        self.drain()
        self.assertEqual(len(self.captured), 1)
        self.assertEqual(
            [item["excerpt"] for item in self.captured[0]["utterances"]],
            ["question", "complete answer"],
        )
        # Even after ACK removed pending state, later snapshots cannot create
        # another activity. No persistent seen-message database is needed.
        self.insert("message.updated", question)
        self.insert("message.updated", answer)
        self.drain()
        self.assertEqual(len(self.captured), 1)
        self.assertEqual(_load(self.state)["sequence"], self.sequence)

    def test_queued_message_binds_by_user_message_id(self):
        question = self.message("question", run_id=None)
        self.drain()
        self.assertEqual(len(self.captured), 0)
        self.run_event("starting", message_id="question", run_id="run-1", event_type="run.created")
        self.insert("message.updated", {**question, "runId": "run-1"})
        self.message("answer", "assistant", run_id="run-1")
        self.run_event("completed", message_id="question", run_id="run-1")
        self.drain()
        self.assertEqual(len(self.captured), 1)
        self.assertEqual(len(self.captured[0]["utterances"]), 2)

    def test_imported_and_automatic_messages_are_not_human_activity(self):
        for extras in (
            {"createdBy": "agent"}, {"createdBy": "system"},
            {"scheduledTaskId": "schedule-1"}, {"senderThreadId": "agent-thread"},
            {"notification": {"type": "wake"}}, {"workflowScript": {}},
            {"context": {"guest": {"id": "guest"}}}, {"context": {"guest": False}},
        ):
            self.message(f"automatic-{self.sequence}", **extras)
        imported = {
            "id": "old-message", "threadId": "thread-1", "runId": None,
            "role": "user", "createdBy": "user", "creationSource": "server",
            "text": "already captured", "streaming": False,
            "createdAt": _timestamp(1), "updatedAt": _timestamp(1),
        }
        for namespace in ("migration:v1", "agent-session-import:v2", "thread-import:v1"):
            old = {**imported, "id": f"{namespace}-old"}
            self.insert("message.updated", old, event_id=f"{namespace}:message:old")
            self.insert("message.updated", old)
        guest = self.message("guest", context={"guest": {}})
        self.insert("message.updated", {**guest, "context": {}})
        self.message("real human message", context={"guest": None})
        self.insert("thread.settled", {"id": "thread-1", "settledAt": _timestamp(20)})
        self.drain()
        self.assertEqual(len(self.captured), 1)
        self.assertEqual(self.captured[0]["utterances"][0]["excerpt"], "real human message")

    def test_promotion_rebinds_original_across_single_event_pages(self):
        self.run_event("running", "other", "target", provider_instance_id="target-provider")
        self.run_event("queued", "q", "queue", event_type="run.created")
        original = self.message("q", run_id="queue", text="original")
        self.run_event("cancelled", "q", "queue", command_id="promote")
        self.insert("node.updated", {}, command_id="promote")
        self.insert("message.updated", {**original, "runId": "target", "text": "copy"},
                    command_id="promote")
        self.message("answer", "assistant", run_id="target")
        self.drain()
        self.assertEqual(self.captured, [])
        self.run_event("completed", "other", "target", provider_instance_id=None)
        self.drain()
        self.assertEqual(len(self.captured), 1)
        capture = self.captured[0]
        self.assertEqual(capture["event_id"], "t3:event:event-3")
        self.assertEqual(capture["source_sequence"], 3)
        self.assertEqual(capture["provider"], "target-provider")
        self.assertEqual([x["excerpt"] for x in capture["utterances"]], ["original", "answer"])

    def test_plain_cancellation_ignores_unrelated_reuse(self):
        self.run_event("queued", "q", "queue")
        original = self.message("q", run_id="queue")
        self.run_event("cancelled", "q", "queue", command_id="cancel")
        self.insert("message.updated", {**original, "runId": "target"}, command_id="other")
        self.drain()
        self.assertEqual([x["event_id"] for x in self.captured], ["t3:event:event-2"])

    def test_inbox_enumeration_failure_cannot_advance_cursor(self):
        self.message("question")
        with mock.patch("os.scandir", side_effect=OSError(errno.EIO, "scan failed")):
            with self.assertRaises(OSError):
                self.export()
        self.assertFalse(self.state.exists())
        self.assertEqual(list(self.inbox.iterdir()), [])

    def test_terminal_run_keeps_all_steering_messages(self):
        self.message("question", run_id="run-1")
        self.message("steering", run_id="run-1")
        self.message("ambiguous answer", "assistant", run_id="run-1")
        self.run_event("interrupted", message_id="question", run_id="run-1")
        self.drain()
        self.assertEqual(len(self.captured), 2)
        self.assertTrue(all(len(item["utterances"]) == 1 for item in self.captured))

    def test_capture_failure_retries_same_identity(self):
        self.message("question", run_id="run-1")
        self.run_event("failed", message_id="question", run_id="run-1")
        self.export(limit=512)
        attempted = []

        def fail_after_write(payload):
            attempted.append(payload)
            raise OSError("simulated lost ACK")

        bridge = self.bridge(capture=fail_after_write)
        prepared = bridge.prepare_once()
        with self.assertRaises(BRIDGE.CaptureDeferred):
            bridge.capture_once(audited_batch=prepared.ready_batch)
        self.now += dt.timedelta(minutes=2)
        self.drain()
        self.assertEqual(len(self.captured), 1)
        self.assertEqual(attempted[0]["event_id"], self.captured[0]["event_id"])
        self.assertEqual(self.bridge().inspect_once().pending_exchanges, 0)

    def test_legacy_cursor_survives_database_copy_and_checks_ancestry(self):
        self.insert("thread.message-sent", {
            "threadId": "thread-1", "messageId": "legacy", "role": "user",
            "text": "legacy question", "streaming": False,
        })
        self.insert("thread.settled", {"threadId": "thread-1"})
        self.drain()
        self.assertEqual(len(self.captured), 1)
        original_cursor = _load(self.state)
        copied = self.root / "copied-statev2.sqlite"
        with contextlib.closing(sqlite3.connect(copied)) as destination:
            self.connection.backup(destination)
        self.connection.close()
        self.database = copied
        self.database.chmod(0o600)
        self.connection = sqlite3.connect(copied)
        self.addCleanup(self.connection.close)
        self.message("new question")
        self.run_event("completed", message_id="new question")
        self.drain()
        self.assertEqual(len(self.captured), 2)
        self.assertEqual(original_cursor["event_id"], "event-2")
        cursor = _load(self.state)
        self.connection.execute(
            "UPDATE orchestration_events SET event_id = 'wrong-ancestry' WHERE sequence = ?",
            (cursor["sequence"],),
        )
        self.connection.commit()
        with self.assertRaisesRegex(EXPORTER.ExportError, "ancestry changed"):
            self.export()

    def test_midpage_projection_failure_leaves_inbox_and_cursor_untouched(self):
        self.message("valid-first")
        self.message("invalid-second", text=123)
        with self.assertRaisesRegex(EXPORTER.ExportError, "payload.text must be a string"):
            self.export(limit=10)
        self.assertEqual(list(self.inbox.glob("*.json")), [])
        self.assertFalse(self.state.exists())

    def test_null_attachments_export_as_no_attachments(self):
        self.message("question", run_id="run-1", attachments=None)
        self.run_event("completed", message_id="question", run_id="run-1")
        self.drain()
        self.assertEqual(len(self.captured), 1)

    def test_over_limit_attachments_preserve_remainder_count_across_bridge(self):
        attachments = [
            {"type": "file", "name": f"f{i}.txt", "mimeType": "text/plain"}
            for i in range(10)
        ]
        self.message("q-att", run_id="run-1", text="", attachments=attachments)
        self.run_event("completed", message_id="q-att", run_id="run-1")
        self.drain()
        self.assertEqual(len(self.captured), 1)
        excerpt = self.captured[0]["utterances"][0]["excerpt"]
        self.assertIn("첨부 10개:", excerpt)
        self.assertIn("그 외 2개", excerpt)

    def test_v2_run_provider_instance_id_propagates_to_capture(self):
        self.message("q-agy", run_id="run-agy")
        self.run_event(
            "running",
            message_id="q-agy",
            run_id="run-agy",
            event_type="run.created",
            provider_instance_id="antigravity",
        )
        self.message("a-agy", "assistant", run_id="run-agy", text="agy answer")
        self.run_event(
            "completed",
            message_id="q-agy",
            run_id="run-agy",
            event_type="run.updated",
            provider_instance_id=None,
        )

        self.message("q-claude", run_id="run-claude")
        self.message("a-claude", "assistant", run_id="run-claude", text="claude answer")
        self.run_event(
            "completed",
            message_id="q-claude",
            run_id="run-claude",
            event_type="run.updated",
            provider_instance_id="claudeAgent",
        )

        self.message("q-default", run_id="run-default")
        self.message("a-default", "assistant", run_id="run-default", text="codex answer")
        self.run_event(
            "completed",
            message_id="q-default",
            run_id="run-default",
            event_type="run.updated",
            provider_instance_id=None,
        )

        self.drain()
        self.assertEqual([item["provider"] for item in self.captured], [
            "antigravity",
            "claudeAgent",
            "codex",
        ])
        self.assertIn("antigravity 제공자가 응답했다.", self.captured[0]["summary"])
        self.assertIn("antigravity 제공자의 응답이다.", self.captured[0]["utterances"][1]["summary"])
        self.assertIn("claudeAgent 제공자가 응답했다.", self.captured[1]["summary"])
        self.assertIn("claudeAgent 제공자의 응답이다.", self.captured[1]["utterances"][1]["summary"])

    def test_v2_run_created_before_message_preserves_provider_across_null_completion(self):
        self.run_event(
            "running",
            message_id="q-early",
            run_id="run-early",
            event_type="run.created",
            provider_instance_id="antigravity",
        )
        self.message("q-early", run_id="run-early")
        self.message("a-early", "assistant", run_id="run-early", text="early answer")
        self.run_event(
            "completed",
            message_id="q-early",
            run_id="run-early",
            event_type="run.updated",
            provider_instance_id=None,
        )
        self.drain()
        self.assertEqual(len(self.captured), 1)
        self.assertEqual(self.captured[0]["provider"], "antigravity")


if __name__ == "__main__":
    _ = unittest.main()
