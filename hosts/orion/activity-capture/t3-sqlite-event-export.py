#!/usr/bin/env python3
"""Copy a bounded page of persisted T3 events into the activity inbox.

T3's SQLite database is transport, not semantic memory.  This adapter only
reads it, projects the events needed by the activity bridge, and advances
an anchored cursor after the private spool page is durable.
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
import os
import sqlite3
import stat
import sys
import tempfile
from collections.abc import Iterator
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import TypedDict, cast, final
from urllib.parse import quote


STATE_SCHEMA = "t3.sqlite-event-export-state.v1"
MAX_PAGE_SIZE = 512
MAX_TEXT_CHARS = 600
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


class ExportState(TypedDict):
    """Durable anchored source cursor."""

    schema: str
    sequence: int
    event_id: str | None


@dataclass(frozen=True)
class Snapshot:
    """One bounded SQLite snapshot result."""

    rows: list[SqlRow]
    through_sequence: int
    through_event_id: str | None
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


def _private_directory(path: Path, label: str) -> None:
    try:
        details = path.lstat()
    except FileNotFoundError as error:
        raise ExportError(f"{label} does not exist: {path}") from error
    if (
        not stat.S_ISDIR(details.st_mode)
        or details.st_uid != os.geteuid()
        or stat.S_IMODE(details.st_mode) != 0o700
    ):
        raise ExportError(f"{label} must be caller-owned with mode 0700")


def _private_file_details(details: os.stat_result, label: str) -> None:
    if (
        not stat.S_ISREG(details.st_mode)
        or details.st_uid != os.geteuid()
        or stat.S_IMODE(details.st_mode) != 0o600
    ):
        raise ExportError(f"{label} must be caller-owned with mode 0600")


def _private_database(path: Path) -> None:
    _private_directory(path.parent, "T3 database parent")
    try:
        details = path.lstat()
    except FileNotFoundError as error:
        raise ExportError(f"T3 database does not exist: {path}") from error
    _private_file_details(details, "T3 database")


def _fsync_directory(path: Path) -> None:
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def _serialize(value: object) -> str:
    return (
        json.dumps(
            value,
            ensure_ascii=False,
            allow_nan=False,
            sort_keys=True,
            separators=(",", ":"),
        )
        + "\n"
    )


@contextlib.contextmanager
def _staged_private_file(path: Path, contents: str) -> Iterator[Path]:
    descriptor, temporary_name = tempfile.mkstemp(
        dir=path.parent,
        prefix=f".{path.name}.",
    )
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as output:
            os.fchmod(output.fileno(), 0o600)
            _ = output.write(contents)
            output.flush()
            os.fsync(output.fileno())
        yield temporary
    finally:
        temporary.unlink(missing_ok=True)


def _atomic_write(path: Path, contents: str) -> None:
    with _staged_private_file(path, contents) as temporary:
        _ = temporary.replace(path)
        _fsync_directory(path.parent)


def _install_event(path: Path, contents: str) -> None:
    with _staged_private_file(path, contents) as temporary:
        try:
            os.link(temporary, path, follow_symlinks=False)
        except FileExistsError as error:
            raise ExportError(
                f"inbox event already exists: {path.name}"
            ) from error


def _load_state(path: Path) -> ExportState:
    flags = os.O_RDONLY | os.O_CLOEXEC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        descriptor = os.open(path, flags)
    except FileNotFoundError:
        return {"schema": STATE_SCHEMA, "sequence": 0, "event_id": None}
    except OSError as error:
        raise ExportError(
            "export cursor must be a caller-owned regular file with mode 0600"
        ) from error
    try:
        _private_file_details(os.fstat(descriptor), "export cursor")
        stream = os.fdopen(descriptor, "r", encoding="utf-8")
    except BaseException:
        os.close(descriptor)
        raise
    try:
        with stream:
            decoded = cast(object, json.loads(stream.read()))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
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
    return {"schema": STATE_SCHEMA, "sequence": sequence, "event_id": event_id}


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


def _project_attachments(value: object) -> list[JsonObject]:
    if not isinstance(value, list):
        raise ExportError("payload.attachments must be an array")
    projected: list[JsonObject] = []
    for index, raw in enumerate(cast(list[object], value)[:8]):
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
    return projected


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
            payload["attachments"] = _project_attachments(
                raw.get("attachments")
            )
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


def _read_snapshot(database: Path, state: ExportState, limit: int) -> Snapshot:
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
            high_sequence, high_event_id = 0, None
        else:
            high = _row(high_value)
            high_sequence = _positive_sequence(
                high.get("sequence"), "high-water"
            )
            high_event_id = _text(high.get("event_id"), "high-water event_id")

        cursor = state["sequence"]
        if cursor > high_sequence:
            raise ExportError("export cursor is ahead of the T3 event store")
        if cursor:
            anchor_value = cast(
                object,
                connection.execute(
                    """
                    SELECT event_id
                    FROM orchestration_events
                    WHERE sequence = ?
                    """,
                    (cursor,),
                ).fetchone(),
            )
            anchor = _row(anchor_value) if anchor_value is not None else None
            if anchor is None or anchor.get("event_id") != state["event_id"]:
                raise ExportError(
                    "T3 event-store ancestry changed at the cursor"
                )

        placeholders = ",".join("?" for _ in SELECTED_EVENT_TYPES)
        page_query = f"""
            SELECT current.sequence, current.event_id, current.event_type,
                   current.occurred_at, current.payload_json
            FROM orchestration_events AS current
            WHERE current.sequence > ? AND current.sequence <= ?
              AND current.event_type IN ({placeholders})
              AND current.event_id NOT LIKE 'migration:v1:%'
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
            through_sequence = _positive_sequence(
                rows[-1].get("sequence"), "page frontier"
            )
            through_event_id = _text(
                rows[-1].get("event_id"), "page frontier event_id"
            )
        else:
            through_sequence, through_event_id = high_sequence, high_event_id
        connection.rollback()
        return Snapshot(
            rows=rows,
            through_sequence=through_sequence,
            through_event_id=through_event_id,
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
    except json.JSONDecodeError as error:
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
    return {
        "sequence": _positive_sequence(row.get("sequence"), "event sequence"),
        "eventId": _text(row.get("event_id"), "event_id"),
        "occurredAt": _text(row.get("occurred_at"), "occurred_at"),
        "type": event_type,
        "payload": _project_payload(event_type, payload),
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
    _private_database(database)
    _private_directory(inbox, "activity inbox")
    _private_directory(state_path.parent, "activity runtime")
    if lock_path.parent != state_path.parent:
        raise ExportError(
            "transport lock and cursor must share a private parent"
        )

    lock_descriptor = os.open(
        lock_path,
        os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | os.O_NOFOLLOW,
        0o600,
    )
    try:
        _private_file_details(os.fstat(lock_descriptor), "transport lock")
        fcntl.flock(lock_descriptor, fcntl.LOCK_EX)
        state = _load_state(state_path)
        if next(inbox.glob("*.json"), None) is not None:
            raise ExportDeferredError(
                "activity inbox still has an undrained page"
            )

        snapshot = _read_snapshot(database, state, limit)
        projected: list[tuple[int, str]] = []
        for row in snapshot.rows:
            event = _project_event(row)
            sequence = cast(int, event["sequence"])
            projected.append(
                (sequence, _serialize({"contractVersion": 1, "event": event}))
            )
        for sequence, payload in projected:
            _install_event(inbox / f"{sequence:020d}.json", payload)
        if projected:
            _fsync_directory(inbox)

        if snapshot.through_sequence != state["sequence"]:
            if (
                snapshot.through_sequence == 0
                or snapshot.through_event_id is None
            ):
                raise ExportError(
                    "non-empty source frontier has no event anchor"
                )
            _atomic_write(
                state_path,
                _serialize(
                    {
                        "schema": STATE_SCHEMA,
                        "sequence": snapshot.through_sequence,
                        "event_id": snapshot.through_event_id,
                    }
                ),
            )
        return ExportReport(
            from_sequence=state["sequence"],
            through_sequence=snapshot.through_sequence,
            snapshot_high_water=snapshot.high_water,
            exported_events=len(snapshot.rows),
            more_events=snapshot.more_events,
        )
    finally:
        os.close(lock_descriptor)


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
    except (ExportError, OSError, sqlite3.Error) as error:
        print(f"T3 activity export failed: {error}", file=sys.stderr)
        return 2
    if report.exported_events or report.more_events:
        print(_serialize(asdict(report)), end="")
    return 75 if report.more_events else 0


if __name__ == "__main__":
    raise SystemExit(main())
