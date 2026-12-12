#!/usr/bin/env python3
"""Copy a bounded page of persisted T3 events into the activity inbox.

T3's SQLite database is transport, not semantic memory.  This adapter only
reads it, projects the events needed by the activity bridge, and advances
an anchored cursor after the private spool page is durable.
"""

from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import cast, final
from urllib.parse import quote

_SCRIPT_DIR = str(Path(__file__).resolve().parent)
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from private_io import (  # noqa: E402
    MAX_INBOX_EVENTS,
    MAX_RECORD_BYTES,
    PrivateIoError,
    atomic_write_text,
    exclusive_lock,
    fsync_directory,
    inbox_files,
    read_private_text,
    require_private_directory,
    require_private_file_details,
    serialize_json,
    staged_private_file,
)


STATE_SCHEMA = "t3.sqlite-event-export-state.v1"
MAX_PAGE_SIZE = MAX_INBOX_EVENTS
MAX_TEXT_CHARS = 600
MAX_PROJECTED_ATTACHMENTS = 8
SELECTED_EVENT_TYPES = (
    "thread.message-sent",
    "thread.session-set",
    "thread.settled",
    "thread.turn-interrupt-requested",
    "thread.turn-start-requested",
    "message.updated",
    "run.created",
    "run.updated",
)
ATTACHMENT_FIELDS = {"type": 50, "name": 120, "mimeType": 100}

JsonObject = dict[str, object]
SqlRow = dict[str, object]


@dataclass(frozen=True)
class CursorAnchor:
    """Durable non-empty source cursor anchor."""

    sequence: int
    event_id: str

    def __post_init__(self) -> None:
        if self.sequence < 1 or not self.event_id:
            raise ExportError("cursor anchor requires a positive sequence and non-empty event_id")


@dataclass(frozen=True)
class Snapshot:
    """One bounded SQLite snapshot result."""

    rows: list[SqlRow]
    frontier: CursorAnchor | None
    high_water: int
    more_events: bool


@dataclass(frozen=True)
class ExportReport:
    """Small operator-facing report for one adapter run."""

    from_sequence: int
    through_sequence: int
    snapshot_high_water: int
    exported_events: int
    more_events: bool


class ExportError(RuntimeError):
    """The source or private transport boundary is unsafe."""


class ExportDeferredError(ExportError):
    """The current spool page must drain before another page is made."""


def _private_database(path: Path) -> None:
    require_private_directory(path.parent, "T3 database parent")
    try:
        details = path.lstat()
    except FileNotFoundError as error:
        raise ExportError(f"T3 database does not exist: {path}") from error
    require_private_file_details(details, "T3 database")


def _install_event(path: Path, contents: str) -> None:
    with staged_private_file(path, contents) as temporary:
        try:
            os.link(temporary, path, follow_symlinks=False)
        except FileExistsError as error:
            raise ExportError(
                f"inbox event already exists: {path.name}"
            ) from error


def _load_state(path: Path) -> CursorAnchor | None:
    try:
        raw = read_private_text(
            path,
            "export cursor",
            unreadable_message="export cursor is unreadable",
        )
    except FileNotFoundError:
        return None
    try:
        decoded = cast(object, json.loads(raw))
    except (ValueError, RecursionError) as error:
        raise ExportError("export cursor is unreadable") from error
    if not isinstance(decoded, dict):
        raise ExportError("export cursor must be one JSON object")
    value = cast(JsonObject, decoded)
    sequence = value.get("sequence")
    event_id = value.get("event_id")
    if (
        set(value) != {"schema", "sequence", "event_id"}
        or value.get("schema") != STATE_SCHEMA
        or not isinstance(sequence, int)
        or isinstance(sequence, bool)
        or sequence < 0
        or (event_id is not None and (not isinstance(event_id, str) or not event_id))
        or (sequence == 0) != (event_id is None)
    ):
        raise ExportError("export cursor is malformed")
    if sequence == 0:
        return None
    return CursorAnchor(sequence=sequence, event_id=cast(str, event_id))


def _text(value: object, field: str) -> str:
    if not isinstance(value, str) or not value:
        raise ExportError(f"{field} must be a non-empty string")
    return value


def _object(value: object, field: str) -> JsonObject:
    if not isinstance(value, dict):
        raise ExportError(f"{field} must be an object")
    return cast(JsonObject, value)


def _pick(value: JsonObject, fields: tuple[str, ...]) -> JsonObject:
    return {field: value[field] for field in fields if field in value}


def _project_attachments(value: object) -> tuple[int, list[JsonObject]]:
    if not isinstance(value, list):
        raise ExportError("payload.attachments must be an array")
    attachments = cast(list[object], value)
    projected: list[JsonObject] = []
    for index, raw in enumerate(attachments[:MAX_PROJECTED_ATTACHMENTS]):
        attachment = _object(raw, f"payload.attachments[{index}]")
        projected.append(
            {
                field: _text(
                    attachment.get(field),
                    f"payload.attachments[{index}].{field}",
                )[:limit]
                for field, limit in ATTACHMENT_FIELDS.items()
            }
        )
    return len(attachments), projected


def _project_payload(event_type: str, raw: JsonObject) -> JsonObject:
    if event_type == "thread.message-sent":
        payload = _pick(
            raw,
            (
                "threadId",
                "messageId",
                "role",
                "text",
                "turnId",
                "streaming",
                "createdAt",
                "updatedAt",
            ),
        )
        text = raw.get("text")
        if not isinstance(text, str):
            raise ExportError("payload.text must be a string")
        payload["text"] = text[:MAX_TEXT_CHARS]
        if raw.get("attachments") is not None:
            total_attachments, projected_attachments = _project_attachments(
                raw.get("attachments")
            )
            payload["attachments"] = projected_attachments
            payload["attachmentCount"] = total_attachments
        return payload
    if event_type == "thread.session-set":
        payload = _pick(raw, ("threadId",))
        payload["session"] = _pick(
            _object(raw.get("session"), "payload.session"),
            (
                "threadId",
                "status",
                "providerName",
                "activeTurnId",
                "updatedAt",
            ),
        )
        return payload
    fields = {
        "thread.settled": ("threadId", "settledAt", "updatedAt"),
        "thread.turn-interrupt-requested": ("threadId", "turnId", "createdAt"),
        "thread.turn-start-requested": ("threadId", "messageId", "createdAt"),
        "run.created": ("id", "threadId", "userMessageId", "status", "providerInstanceId"),
        "run.updated": ("id", "threadId", "userMessageId", "status", "providerInstanceId"),
    }
    try:
        return _pick(raw, fields[event_type])
    except KeyError as error:
        raise ExportError(
            f"unsupported selected event type: {event_type}"
        ) from error


def _row(value: object) -> SqlRow:
    if not isinstance(value, sqlite3.Row):
        raise ExportError("SQLite returned an unsupported row")
    return {key: cast(object, value[key]) for key in value.keys()}


def _positive_sequence(value: object, field: str) -> int:
    if not isinstance(value, int) or isinstance(value, bool) or value < 1:
        raise ExportError(f"{field} must be a positive integer")
    return value


def _read_snapshot(database: Path, anchor: CursorAnchor | None, limit: int) -> Snapshot:
    uri = f"file:{quote(str(database), safe='/')}?mode=ro"
    connection = sqlite3.connect(uri, uri=True, timeout=5.0)
    connection.row_factory = sqlite3.Row
    try:
        _ = connection.execute("PRAGMA query_only = ON")
        _ = connection.execute("PRAGMA busy_timeout = 5000")
        _ = connection.execute("BEGIN")
        high_query = """
            SELECT sequence, event_id
            FROM orchestration_events
            ORDER BY sequence DESC
            LIMIT 1
        """
        high_value = cast(
            object,
            connection.execute(high_query).fetchone(),
        )
        if high_value is None:
            high_anchor: CursorAnchor | None = None
            high_sequence = 0
        else:
            high = _row(high_value)
            high_sequence = _positive_sequence(
                high.get("sequence"), "high-water"
            )
            high_anchor = CursorAnchor(
                sequence=high_sequence,
                event_id=_text(high.get("event_id"), "high-water event_id"),
            )

        cursor = anchor.sequence if anchor is not None else 0
        if cursor > high_sequence:
            raise ExportError("export cursor is ahead of the T3 event store")
        if anchor is not None:
            anchor_value = cast(
                object,
                connection.execute(
                    """
                    SELECT event_id
                    FROM orchestration_events
                    WHERE sequence = ?
                    """,
                    (anchor.sequence,),
                ).fetchone(),
            )
            row_anchor = _row(anchor_value) if anchor_value is not None else None
            if row_anchor is None or row_anchor.get("event_id") != anchor.event_id:
                raise ExportError(
                    "T3 event-store ancestry changed at the cursor"
                )

        placeholders = ",".join("?" for _ in SELECTED_EVENT_TYPES)
        # Promotion cancels a queued run and reuses its message in the same
        # committed command. Look past LIMIT inside this snapshot, projecting
        # only the target ID. The duplicate check still sees *all* history.
        page_query = f"""
            WITH live AS NOT MATERIALIZED (
              SELECT * FROM orchestration_events
              WHERE event_id NOT LIKE 'migration:v1:%'
                AND event_id NOT LIKE 'agent-session-import:v2:%'
                AND event_id NOT LIKE 'thread-import:v1:%'
                AND (event_type NOT IN ('message.updated', 'thread.message-sent')
                     OR json_extract(payload_json, '$.context.guest') IS NULL)
            )
            SELECT current.sequence, current.event_id, current.event_type,
                   current.occurred_at, current.payload_json,
                   CASE WHEN current.event_type = 'run.updated'
                         AND current.command_id IS NOT NULL AND current.command_id != ''
                         AND json_extract(current.payload_json, '$.status') = 'cancelled'
                   THEN (
                     SELECT json_extract(steer.payload_json, '$.runId')
                     FROM live AS steer
                     WHERE steer.aggregate_kind = current.aggregate_kind
                       AND steer.stream_id = current.stream_id
                       AND steer.sequence > current.sequence
                       AND steer.command_id = current.command_id
                       AND steer.event_type = 'message.updated'
                       AND json_extract(steer.payload_json, '$.role') = 'user'
                       AND json_extract(steer.payload_json, '$.createdBy') = 'user'
                       AND json_extract(steer.payload_json, '$.threadId')
                           = json_extract(current.payload_json, '$.threadId')
                       AND json_extract(steer.payload_json, '$.id')
                           = json_extract(current.payload_json, '$.userMessageId')
                       AND json_extract(steer.payload_json, '$.runId')
                           != json_extract(current.payload_json, '$.id')
                     ORDER BY steer.sequence LIMIT 1
                   ) END AS promoted_to
            FROM live AS current
            WHERE current.sequence > ? AND current.sequence <= ?
              AND current.event_type IN ({placeholders})
              AND (
                current.event_type != 'message.updated'
                OR (
                  (
                    (json_extract(current.payload_json, '$.role') = 'user'
                     AND json_extract(current.payload_json, '$.createdBy') = 'user'
                     AND json_extract(current.payload_json, '$.scheduledTaskId') IS NULL
                     AND json_extract(current.payload_json, '$.senderThreadId') IS NULL
                     AND json_extract(current.payload_json, '$.notification') IS NULL
                     AND json_extract(current.payload_json, '$.workflowScript') IS NULL)
                    OR
                    (json_extract(current.payload_json, '$.role') = 'assistant'
                     AND json_extract(current.payload_json, '$.streaming') = 0)
                  )
                  AND NOT EXISTS (
                    SELECT 1 FROM orchestration_events AS earlier
                    WHERE earlier.aggregate_kind = current.aggregate_kind
                      AND earlier.stream_id = current.stream_id
                      AND earlier.sequence < current.sequence
                      AND earlier.event_type = 'message.updated'
                      AND json_extract(earlier.payload_json, '$.id')
                          = json_extract(current.payload_json, '$.id')
                      AND (json_extract(current.payload_json, '$.role') = 'user'
                           OR json_extract(earlier.payload_json, '$.streaming') = 0)
                  )
                )
              )
            ORDER BY current.sequence
            LIMIT ?
        """  # noqa: S608 -- placeholders are fixed constants.
        values = cast(
            list[object],
            connection.execute(
                page_query,
                (cursor, high_sequence, *SELECTED_EVENT_TYPES, limit + 1),
            ).fetchall(),
        )
        fetched = [_row(value) for value in values]
        more_events = len(fetched) > limit
        rows = fetched[:limit]
        if more_events:
            frontier: CursorAnchor | None = CursorAnchor(
                sequence=_positive_sequence(
                    rows[-1].get("sequence"), "page frontier"
                ),
                event_id=_text(
                    rows[-1].get("event_id"), "page frontier event_id"
                ),
            )
        else:
            frontier = high_anchor
        connection.rollback()
        return Snapshot(
            rows=rows,
            frontier=frontier,
            high_water=high_sequence,
            more_events=more_events,
        )
    finally:
        connection.close()


def _project_event(row: SqlRow) -> JsonObject:
    event_type = _text(row.get("event_type"), "event_type")
    if event_type not in SELECTED_EVENT_TYPES:
        raise ExportError(
            f"query returned an unselected event type: {event_type}"
        )
    payload_json = row.get("payload_json")
    if not isinstance(payload_json, str):
        raise ExportError("payload_json must be text")
    try:
        raw_payload = cast(object, json.loads(payload_json))
    except (ValueError, RecursionError) as error:
        raise ExportError("payload_json is invalid") from error
    payload = _object(raw_payload, "payload_json")
    if event_type == "message.updated":
        # V2 stores complete snapshots, not V1's text deltas. The query emits
        # only the first user snapshot / first completed assistant snapshot,
        # even across pages and restarts, without another durable seen-ID set.
        payload = {
            **payload,
            "messageId": payload.get("id"),
            "turnId": payload.get("runId"),
        }
        event_type = "thread.message-sent"
    elif event_type == "thread.settled" and "threadId" not in payload:
        payload = {**payload, "threadId": payload.get("id")}
    projected = _project_payload(event_type, payload)
    if row.get("promoted_to") is not None:
        projected["promotedToRunId"] = _text(row["promoted_to"], "promotedToRunId")
    return {
        "sequence": _positive_sequence(row.get("sequence"), "event sequence"),
        "eventId": _text(row.get("event_id"), "event_id"),
        "occurredAt": _text(row.get("occurred_at"), "occurred_at"),
        "type": event_type,
        "payload": projected,
    }


def export_events(
    *,
    database: Path,
    inbox: Path,
    state_path: Path,
    lock_path: Path,
    limit: int = MAX_PAGE_SIZE,
) -> ExportReport:
    """Export one durable page and return its source frontier."""
    if limit < 1 or limit > MAX_PAGE_SIZE:
        raise ExportError(f"limit must be between 1 and {MAX_PAGE_SIZE}")
    try:
        _private_database(database)
        require_private_directory(inbox, "activity inbox")
        require_private_directory(state_path.parent, "activity runtime")
        if lock_path.parent != state_path.parent:
            raise ExportError(
                "transport lock and cursor must share a private parent"
            )

        with exclusive_lock(lock_path, label="transport lock"):
            anchor = _load_state(state_path)
            if inbox_files(inbox):
                raise ExportDeferredError(
                    "activity inbox still has an undrained page"
                )

            snapshot = _read_snapshot(database, anchor, limit)
            projected: list[tuple[int, str]] = []
            for row in snapshot.rows:
                event = _project_event(row)
                sequence = cast(int, event["sequence"])
                contents = serialize_json({"contractVersion": 1, "event": event})
                if len(contents.encode("utf-8")) > MAX_RECORD_BYTES:
                    raise ExportError("projected event exceeds the file size bound")
                projected.append((sequence, contents))
            for sequence, payload in projected:
                _install_event(inbox / f"{sequence:020d}.json", payload)
            if projected:
                fsync_directory(inbox)

            from_sequence = anchor.sequence if anchor is not None else 0
            through_sequence = (
                snapshot.frontier.sequence if snapshot.frontier is not None else 0
            )
            if snapshot.frontier is not None and snapshot.frontier != anchor:
                atomic_write_text(
                    state_path,
                    serialize_json(
                        {
                            "schema": STATE_SCHEMA,
                            "sequence": snapshot.frontier.sequence,
                            "event_id": snapshot.frontier.event_id,
                        }
                    ),
                    parent_label="activity runtime",
                )
            return ExportReport(
                from_sequence=from_sequence,
                through_sequence=through_sequence,
                snapshot_high_water=snapshot.high_water,
                exported_events=len(snapshot.rows),
                more_events=snapshot.more_events,
            )
    except PrivateIoError as error:
        raise ExportError(str(error)) from error


@final
class CliNamespace(argparse.Namespace):
    """Typed argparse destination."""

    database: Path
    inbox: Path
    state: Path
    lock: Path
    limit: int

    def __init__(self) -> None:
        """Provide concrete defaults for static analysis."""
        super().__init__()
        self.database = Path()
        self.inbox = Path()
        self.state = Path()
        self.lock = Path()
        self.limit = MAX_PAGE_SIZE


def _parse_args(argv: list[str] | None) -> CliNamespace:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument("--database", required=True, type=Path)
    _ = parser.add_argument("--inbox", required=True, type=Path)
    _ = parser.add_argument("--state", required=True, type=Path)
    _ = parser.add_argument("--lock", required=True, type=Path)
    _ = parser.add_argument("--limit", type=int, default=MAX_PAGE_SIZE)
    return parser.parse_args(argv, namespace=CliNamespace())


def main(argv: list[str] | None = None) -> int:
    """Run one bounded export page."""
    args = _parse_args(argv)
    try:
        report = export_events(
            database=args.database,
            inbox=args.inbox,
            state_path=args.state,
            lock_path=args.lock,
            limit=args.limit,
        )
    except ExportDeferredError as error:
        print(f"T3 activity export deferred: {error}", file=sys.stderr)
        return 75
    except (ExportError, OSError, sqlite3.Error, ValueError, RecursionError) as error:
        print(f"T3 activity export failed ({type(error).__name__})", file=sys.stderr)
        return 2
    if report.exported_events or report.more_events:
        print(serialize_json(asdict(report)), end="")
    return 75 if report.more_events else 0


if __name__ == "__main__":
    raise SystemExit(main())
