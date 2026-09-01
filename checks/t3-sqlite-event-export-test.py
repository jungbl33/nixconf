#!/usr/bin/env python3
"""Positive contract check for the read-only T3 event adapter."""

from __future__ import annotations

import datetime as dt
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
    export_events: Callable[..., ExportReportLike]


EXPORTER_PATH = Path(
    os.environ.get(
        "T3_SQLITE_EVENT_EXPORTER",
        Path(__file__).resolve().parents[1]
        / "hosts"
        / "orion"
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


if __name__ == "__main__":
    _ = unittest.main()
