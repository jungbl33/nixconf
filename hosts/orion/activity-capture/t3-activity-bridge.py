#!/usr/bin/env python3
"""Drain replayable T3 orchestration events into SecondBrain activity capture.

The T3 exporter owns immutable JSON files.  This bridge owns only a private,
crash-safe reconstruction queue.  It never treats conversation as proof of
work, completion, or elapsed time; every reconstructed exchange enters the
typed activity boundary with the conservative ``ambiguous`` admission.
"""

from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import TypedDict, cast, final
from urllib.parse import quote
from zoneinfo import ZoneInfo


STATE_SCHEMA = "t3.activity-bridge-state.v2"
INSPECTION_SCHEMA = "t3.activity-bridge-inspection.v1"
REQUEST_SCHEMA = "secondbrain.request.v1"
KST = ZoneInfo("Asia/Seoul")
PORTABLE_ID = re.compile(r"^[A-Za-z0-9._:@/+~-]{1,180}$")
MAX_EXCERPT = 600
MAX_SOURCE_MANIFEST = 512
UNBOUND_PENDING_TIMEOUT = dt.timedelta(minutes=30)
BOUND_PENDING_TIMEOUT = dt.timedelta(hours=12)


JsonObject = dict[str, object]


class PendingExchange(TypedDict):
    user_event_id: str
    thread_id: str
    user_message_id: str
    source_sequence: int
    occurred_at: str
    surface: str
    provider: str
    user_text: str
    assistant_text: str
    assistant_message_ids: list[str]
    attachment_count: int
    attachment_summaries: list[str]
    turn_requested: bool
    turn_id: str | None
    last_observed_at: str


class SourceManifestEntry(TypedDict):
    event_id: str
    occurred_at: str


class BridgeState(TypedDict):
    schema: str
    last_sequence: int
    pending: dict[str, PendingExchange]
    active_turns: dict[str, str]
    ready: list[JsonObject]
    source_manifest: dict[str, SourceManifestEntry]


class BridgeError(RuntimeError):
    """Base class for a local bridge boundary failure."""


class BridgeDataError(BridgeError):
    """An inbox event or private state file violated the bridge contract."""


class CaptureDeferred(BridgeError):
    """A capture failed after its retry payload was durably preserved."""


@dataclass(frozen=True)
class RunReport:
    processed_files: int
    captured_exchanges: int
    awaiting_completion: int
    ready_retries: int
    source_event_count: int
    more_input: bool


@dataclass(frozen=True)
class InspectionReport:
    schema: str
    has_work: bool
    source_events: list[SourceManifestEntry]
    source_event_count: int
    manifest_capacity: int
    manifest_complete: bool
    more_input: bool
    pending_exchanges: int
    ready_count: int
    capture_actionable: bool
    raw_inbox_events: int
    admitted_files: int
    expired_finalized: int
    next_pending_deadline: str | None


Capture = Callable[[JsonObject], object]
Clock = Callable[[], dt.datetime]


def _default_state() -> BridgeState:
    return {
        "schema": STATE_SCHEMA,
        "last_sequence": 0,
        "pending": {},
        "active_turns": {},
        "ready": [],
        "source_manifest": {},
    }


def _single_line(value: str, *, limit: int) -> str:
    collapsed = " ".join(value.split())
    return collapsed[:limit].strip()


def _marker_safe(value: str) -> str:
    return value.replace("<!-- secondbrain:", "<!-- second-brain:")


def _safe_excerpt(value: str) -> str:
    # Activity markers are parser-owned; conversational text cannot introduce
    # one even inside a bounded excerpt.
    return _marker_safe(value.strip())[:MAX_EXCERPT]


def _attachment_metadata(value: object) -> tuple[int, list[str]]:
    if value is None:
        return 0, []
    if not isinstance(value, list):
        raise BridgeDataError("user message attachments must be an array")
    attachments = cast(list[object], value)
    summaries: list[str] = []
    for index, raw_attachment in enumerate(attachments):
        if not isinstance(raw_attachment, dict):
            raise BridgeDataError(f"attachment {index} must be an object")
        attachment = cast(JsonObject, raw_attachment)
        attachment_type = _single_line(
            _marker_safe(_require_string(attachment.get("type"), "attachment.type")),
            limit=50,
        )
        name = _single_line(
            _marker_safe(_require_string(attachment.get("name"), "attachment.name")),
            limit=120,
        )
        mime_type = _single_line(
            _marker_safe(
                _require_string(attachment.get("mimeType"), "attachment.mimeType")
            ),
            limit=100,
        )
        if index < 8:
            summaries.append(f"{name} [{attachment_type}; {mime_type}]")
    return len(attachments), summaries


def _portable_fragment(value: str) -> str:
    if PORTABLE_ID.fullmatch(value):
        return value
    return "sha256-" + hashlib.sha256(value.encode("utf-8")).hexdigest()


def _source_token(value: str) -> str:
    encoded = quote(value, safe="._:@+~-")
    if len(encoded) <= 120:
        return encoded
    return "sha256-" + hashlib.sha256(value.encode("utf-8")).hexdigest()


def _activity_identity(surface: str, kind: str, raw_event_id: str) -> str:
    namespace = _portable_fragment(surface)
    candidate = f"{namespace}:{kind}:{_portable_fragment(raw_event_id)}"
    if len(candidate) <= 240:
        return candidate
    digest = hashlib.sha256(raw_event_id.encode("utf-8")).hexdigest()
    return f"{namespace}:{kind}:sha256-{digest}"


def _now() -> dt.datetime:
    return dt.datetime.now(tz=KST)


def _require_string(value: object, field: str) -> str:
    if not isinstance(value, str) or not value:
        raise BridgeDataError(f"{field} must be a non-empty string")
    return value


def _require_timestamp(value: object, field: str) -> str:
    timestamp = _require_string(value, field)
    try:
        parsed = dt.datetime.fromisoformat(timestamp)
    except ValueError as error:
        raise BridgeDataError(f"{field} must be an ISO timestamp") from error
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise BridgeDataError(f"{field} must include a UTC offset")
    return parsed.isoformat()


def _timestamp_value(value: str) -> dt.datetime:
    parsed = dt.datetime.fromisoformat(value)
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise BridgeDataError("stored timestamp must include a UTC offset")
    return parsed


def _require_private_directory(path: Path, label: str, *, create: bool) -> None:
    if create:
        try:
            path.mkdir(mode=0o700)
        except FileExistsError:
            pass
    try:
        details = path.lstat()
    except FileNotFoundError as error:
        raise BridgeDataError(f"{label} does not exist") from error
    if (
        not stat.S_ISDIR(details.st_mode)
        or details.st_uid != os.geteuid()
        or stat.S_IMODE(details.st_mode) != 0o700
    ):
        raise BridgeDataError(
            f"{label} must be a caller-owned real directory with mode 0700"
        )


def _require_private_file_details(details: os.stat_result, label: str) -> None:
    if (
        not stat.S_ISREG(details.st_mode)
        or details.st_uid != os.geteuid()
        or stat.S_IMODE(details.st_mode) != 0o600
    ):
        raise BridgeDataError(
            f"{label} must be a caller-owned regular file with mode 0600"
        )


def _load_json_file(path: Path) -> JsonObject:
    details = path.lstat()
    _require_private_file_details(details, f"inbox entry {path.name}")
    try:
        decoded = cast(object, json.loads(path.read_text(encoding="utf-8")))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise BridgeDataError(f"cannot decode inbox entry: {path.name}") from error
    if not isinstance(decoded, dict):
        raise BridgeDataError(f"inbox entry must contain one JSON object: {path.name}")
    value = cast(JsonObject, decoded)
    nested = value.get("event")
    if isinstance(nested, dict):
        event = dict(cast(JsonObject, nested))
        source = value.get("source")
        source_object = cast(JsonObject, source) if isinstance(source, dict) else None
        for field in ("surface", "provider"):
            supplied = value.get(field)
            if supplied is None and source_object is not None:
                supplied = source_object.get(field)
            if supplied is not None:
                event[f"_activity_{field}"] = supplied
        return event
    return value


def _pending_from_json(value: object) -> PendingExchange:
    if not isinstance(value, dict):
        raise BridgeDataError("pending exchange is malformed")
    item = cast(JsonObject, value)
    source_sequence = item.get("source_sequence")
    message_ids = item.get("assistant_message_ids")
    attachment_count = item.get("attachment_count")
    attachment_summaries = item.get("attachment_summaries")
    user_text = item.get("user_text")
    assistant_text = item.get("assistant_text")
    turn_requested = item.get("turn_requested")
    turn_id_value = item.get("turn_id")
    if (
        not isinstance(source_sequence, int)
        or isinstance(source_sequence, bool)
        or not isinstance(message_ids, list)
        or not isinstance(attachment_count, int)
        or isinstance(attachment_count, bool)
        or attachment_count < 0
        or not isinstance(attachment_summaries, list)
        or not isinstance(user_text, str)
        or not isinstance(assistant_text, str)
        or not isinstance(turn_requested, bool)
        or (turn_id_value is not None and not isinstance(turn_id_value, str))
    ):
        raise BridgeDataError("pending exchange is malformed")
    parsed_message_ids: list[str] = []
    for message_id in cast(list[object], message_ids):
        if not isinstance(message_id, str):
            raise BridgeDataError("pending exchange is malformed")
        parsed_message_ids.append(message_id)
    parsed_attachment_summaries: list[str] = []
    for summary in cast(list[object], attachment_summaries):
        if not isinstance(summary, str):
            raise BridgeDataError("pending exchange is malformed")
        parsed_attachment_summaries.append(summary)
    if len(parsed_attachment_summaries) > 8:
        raise BridgeDataError("pending attachment metadata exceeds its bound")
    return {
        "user_event_id": _require_string(item.get("user_event_id"), "user_event_id"),
        "thread_id": _require_string(item.get("thread_id"), "thread_id"),
        "user_message_id": _require_string(
            item.get("user_message_id"), "user_message_id"
        ),
        "source_sequence": source_sequence,
        "occurred_at": _require_timestamp(item.get("occurred_at"), "occurred_at"),
        "surface": _event_origin({"surface": item.get("surface")}, "surface", ""),
        "provider": _event_origin(
            {"provider": item.get("provider")}, "provider", ""
        ),
        "user_text": user_text,
        "assistant_text": assistant_text,
        "assistant_message_ids": parsed_message_ids,
        "attachment_count": attachment_count,
        "attachment_summaries": parsed_attachment_summaries,
        "turn_requested": turn_requested,
        "turn_id": (
            _require_string(turn_id_value, "turn_id")
            if turn_id_value is not None
            else None
        ),
        "last_observed_at": _require_timestamp(
            item.get("last_observed_at"), "last_observed_at"
        ),
    }


def _manifest_entry_from_json(value: object) -> SourceManifestEntry:
    if not isinstance(value, dict):
        raise BridgeDataError("source manifest entry is malformed")
    item = cast(JsonObject, value)
    if set(item) != {"event_id", "occurred_at"}:
        raise BridgeDataError("source manifest entry is malformed")
    return {
        "event_id": _require_string(item.get("event_id"), "manifest.event_id"),
        "occurred_at": _require_timestamp(
            item.get("occurred_at"), "manifest.occurred_at"
        ),
    }


def _load_state(path: Path) -> BridgeState:
    try:
        details = path.lstat()
    except FileNotFoundError:
        return _default_state()
    _require_private_file_details(details, "bridge state")
    try:
        decoded = cast(object, json.loads(path.read_text(encoding="utf-8")))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise BridgeDataError("cannot decode bridge state") from error
    if not isinstance(decoded, dict):
        raise BridgeDataError("unsupported bridge state schema")
    value = cast(JsonObject, decoded)
    if value.get("schema") != STATE_SCHEMA:
        raise BridgeDataError("unsupported bridge state schema")
    last_sequence = value.get("last_sequence")
    pending_value = value.get("pending")
    active_turns_value = value.get("active_turns")
    ready_value = value.get("ready")
    manifest_value = value.get("source_manifest")
    if (
        not isinstance(last_sequence, int)
        or isinstance(last_sequence, bool)
        or last_sequence < 0
        or not isinstance(pending_value, dict)
        or not isinstance(active_turns_value, dict)
        or not isinstance(ready_value, list)
        or not isinstance(manifest_value, dict)
    ):
        raise BridgeDataError("malformed bridge state")
    pending: dict[str, PendingExchange] = {}
    for user_event_id, raw_pending in cast(dict[object, object], pending_value).items():
        if not isinstance(user_event_id, str):
            raise BridgeDataError("pending exchange key is malformed")
        parsed_pending = _pending_from_json(raw_pending)
        if parsed_pending["user_event_id"] != user_event_id:
            raise BridgeDataError("pending exchange key does not match its user event")
        pending[user_event_id] = parsed_pending
    active_turns: dict[str, str] = {}
    for thread_id, turn_id in cast(dict[object, object], active_turns_value).items():
        if not isinstance(thread_id, str) or not isinstance(turn_id, str):
            raise BridgeDataError("active turn mapping is malformed")
        active_turns[_require_string(thread_id, "active thread id")] = _require_string(
            turn_id, "active turn id"
        )
    ready: list[JsonObject] = []
    for raw_payload in cast(list[object], ready_value):
        if not isinstance(raw_payload, dict):
            raise BridgeDataError("ready capture payload is malformed")
        ready.append(cast(JsonObject, raw_payload))
    source_manifest: dict[str, SourceManifestEntry] = {}
    manifest_object = cast(dict[object, object], manifest_value)
    if len(manifest_object) > MAX_SOURCE_MANIFEST:
        raise BridgeDataError("source manifest exceeds the audit boundary")
    for event_id, raw_entry in manifest_object.items():
        if not isinstance(event_id, str):
            raise BridgeDataError("source manifest key is malformed")
        entry = _manifest_entry_from_json(raw_entry)
        if entry["event_id"] != event_id:
            raise BridgeDataError("source manifest key does not match its event")
        source_manifest[event_id] = entry

    expected_manifest_ids = {
        _activity_identity(item["surface"], "event", item["user_event_id"])
        for item in pending.values()
    }
    ready_ids: set[str] = set()
    for payload in ready:
        ready_ids.add(_require_string(payload.get("event_id"), "ready.event_id"))
    if len(ready_ids) != len(ready):
        raise BridgeDataError("ready queue contains a duplicate event identity")
    expected_manifest_ids.update(ready_ids)
    if set(source_manifest) != expected_manifest_ids:
        raise BridgeDataError("source manifest does not match pending capture work")

    # V2 steering messages may share a run with the initial user message.
    mapped_turns = {
        (item["thread_id"], item["turn_id"])
        for item in pending.values()
        if item["turn_id"] is not None
    }
    if not set(active_turns.items()).issubset(mapped_turns):
        raise BridgeDataError("active turn mapping has no pending user exchange")
    return {
        "schema": STATE_SCHEMA,
        "last_sequence": last_sequence,
        "pending": pending,
        "active_turns": active_turns,
        "ready": ready,
        "source_manifest": source_manifest,
    }


def _atomic_state_write(path: Path, state_value: BridgeState) -> None:
    _require_private_directory(path.parent, "bridge state parent", create=False)
    serialized = (
        json.dumps(
            state_value,
            ensure_ascii=False,
            allow_nan=False,
            sort_keys=True,
            separators=(",", ":"),
        )
        + "\n"
    )
    descriptor, temporary_name = tempfile.mkstemp(
        dir=path.parent,
        prefix=f".{path.name}.",
    )
    temporary = Path(temporary_name)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8") as output:
            _ = output.write(serialized)
            output.flush()
            _ = os.fsync(output.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            _ = os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        try:
            temporary.unlink()
        except FileNotFoundError:
            pass


def _event_sequence(event: Mapping[str, object], path: Path) -> int:
    sequence = event.get("sequence")
    if not isinstance(sequence, int) or isinstance(sequence, bool) or sequence < 1:
        raise BridgeDataError(f"event sequence is invalid: {path.name}")
    return sequence


def _event_origin(event: Mapping[str, object], field: str, default: str) -> str:
    value = event.get(f"_activity_{field}", event.get(field, default))
    if (
        not isinstance(value, str)
        or not value.strip()
        or len(value.strip()) > 80
        or any(character in value for character in "\r\n")
    ):
        raise BridgeDataError(f"event {field} must be a bounded single-line string")
    normalized = value.strip()
    if (
        "`" in normalized
        or "-->" in normalized
        or "<!-- secondbrain:" in normalized.casefold()
    ):
        raise BridgeDataError(f"event {field} contains a reserved Markdown token")
    return normalized


@final
class ActivityBridge:
    """One serialized, replay-safe drain of an immutable T3 event inbox."""

    def __init__(
        self,
        *,
        inbox: Path,
        state_path: Path,
        capture: Capture,
        surface: str = "t3",
        provider: str = "codex",
        clock: Clock = _now,
    ) -> None:
        self.inbox = inbox
        self.state_path = state_path
        self.capture = capture
        self.surface = surface
        self.provider = provider
        self.clock = clock

    def _capture_payload(self, pending: PendingExchange) -> JsonObject:
        raw_event_id = pending["user_event_id"]
        thread_id = pending["thread_id"]
        message_id = pending["user_message_id"]
        occurred_at = pending["occurred_at"]
        user_text = pending["user_text"]
        assistant_text = pending["assistant_text"]
        attachment_count = pending["attachment_count"]
        attachment_summaries = pending["attachment_summaries"]
        source_sequence = pending["source_sequence"]
        surface = pending["surface"]
        provider = pending["provider"]

        attachment_text = "; ".join(attachment_summaries)
        if attachment_count > len(attachment_summaries):
            attachment_text += (
                ("; " if attachment_text else "")
                + f"그 외 {attachment_count - len(attachment_summaries)}개"
            )
        user_excerpt = _safe_excerpt(user_text)
        if not user_excerpt and attachment_count:
            user_excerpt = _safe_excerpt(f"첨부 {attachment_count}개: {attachment_text}")
        assistant_excerpt = _safe_excerpt(assistant_text)
        obvious_question = "?" in user_text or "？" in user_text
        headline = _single_line(_marker_safe(user_text), limit=150)
        if not headline and attachment_count:
            headline = _single_line(
                _marker_safe(f"첨부 {attachment_count}개: {attachment_text}"), limit=150
            )
        headline = headline or "내용 없는 사용자 발화"
        action = "물었다" if obvious_question else "말했다"
        response = f" {provider} 제공자가 응답했다." if assistant_excerpt else ""
        utterances: list[dict[str, str]] = [
            {
                "role": "user",
                "act": "question" if obvious_question else "utterance",
                "summary": (
                    "사용자가 질문을 남겼다. 신념이나 결정의 증거가 아니다."
                    if obvious_question
                    else "사용자가 발화를 남겼다. 수행·완료·실제 시간의 증거가 아니다."
                ),
                **({"excerpt": user_excerpt} if user_excerpt else {}),
            }
        ]
        if assistant_excerpt:
            utterances.append(
                {
                    "role": "assistant",
                    "act": "utterance",
                    "summary": f"{provider} 제공자의 응답이다. 검증 전 후보다.",
                    "excerpt": assistant_excerpt,
                }
            )

        source_namespace = _portable_fragment(surface)
        return {
            "event_id": _activity_identity(surface, "event", raw_event_id),
            "exchange_id": _activity_identity(surface, "exchange", raw_event_id),
            "occurred_at": occurred_at,
            "now": self.clock().astimezone(KST).isoformat(timespec="seconds"),
            "timezone": "Asia/Seoul",
            "surface": surface,
            "provider": provider,
            "source_ref": (
                f"{source_namespace}:thread:{_source_token(thread_id)}"
                f"/message:{_source_token(message_id)}"
                f"/event:{_source_token(raw_event_id)}"
            ),
            "source_sequence": source_sequence,
            "admission": "ambiguous",
            "exclusion_reason": None,
            "topic": headline,
            "summary": f"사용자가 ‘{headline}’에 관해 {action}.{response}",
            "utterances": utterances,
            "related_owners": [],
            "correction_of": None,
        }

    def _finalize(self, state_value: BridgeState, user_event_id: str) -> None:
        pending_by_event = state_value["pending"]
        ready = state_value["ready"]
        pending = pending_by_event.pop(user_event_id, None)
        if pending is None:
            return
        turn_id = pending["turn_id"]
        if turn_id is not None:
            active_turns = state_value["active_turns"]
            thread_id = pending["thread_id"]
            if active_turns.get(thread_id) == turn_id:
                _ = active_turns.pop(thread_id, None)
        ready.append(self._capture_payload(pending))

    def _wait_frontier(self, value: object, field: str) -> str:
        source = _require_timestamp(value, field)
        observed_at = _timestamp_value(source)
        admitted_at = self.clock()
        if admitted_at.tzinfo is None or admitted_at.utcoffset() is None:
            raise BridgeDataError(
                "bridge clock must return an offset-aware timestamp"
            )
        if admitted_at > observed_at:
            return admitted_at.isoformat(timespec="seconds")
        return source

    def _observe(
        self,
        pending: PendingExchange,
        event: Mapping[str, object],
        payload: Mapping[str, object],
    ) -> None:
        observed_value = payload.get("updatedAt", event.get("occurredAt"))
        observed = self._wait_frontier(observed_value, "observed_at")
        if _timestamp_value(observed) > _timestamp_value(pending["last_observed_at"]):
            pending["last_observed_at"] = observed

    @staticmethod
    def _pending_for_turn(
        state_value: BridgeState, thread_id: str, turn_id: str
    ) -> list[tuple[str, PendingExchange]]:
        return [
            (event_id, item)
            for event_id, item in state_value["pending"].items()
            if item["thread_id"] == thread_id and item["turn_id"] == turn_id
        ]

    def _finalize_turn(
        self, state_value: BridgeState, thread_id: str, turn_id: str
    ) -> None:
        matches = self._pending_for_turn(state_value, thread_id, turn_id)
        if len(matches) == 1:
            self._finalize(state_value, matches[0][0])

    def _finalize_thread(self, state_value: BridgeState, thread_id: str) -> None:
        event_ids = [
            event_id
            for event_id, item in state_value["pending"].items()
            if item["thread_id"] == thread_id
        ]
        for event_id in event_ids:
            self._finalize(state_value, event_id)

    def _map_running_turn(
        self,
        state_value: BridgeState,
        *,
        thread_id: str,
        turn_id: str,
        provider: str | None,
        event: Mapping[str, object],
        payload: Mapping[str, object],
    ) -> None:
        existing = self._pending_for_turn(state_value, thread_id, turn_id)
        candidates = existing or [
            (event_id, item)
            for event_id, item in state_value["pending"].items()
            if item["thread_id"] == thread_id
            and item["turn_requested"]
            and item["turn_id"] is None
        ]
        # More than one pre-turn candidate is genuinely ambiguous. Preserve
        # each user event for timeout capture instead of guessing which one an
        # assistant delta belongs to.
        if len(candidates) != 1:
            return
        pending = candidates[0][1]
        pending["turn_id"] = turn_id
        if provider is not None:
            pending["provider"] = provider
        self._observe(pending, event, payload)
        state_value["active_turns"][thread_id] = turn_id

    @staticmethod
    def _pending_deadline(pending: PendingExchange) -> dt.datetime:
        timeout = (
            BOUND_PENDING_TIMEOUT
            if pending["turn_id"] is not None
            else UNBOUND_PENDING_TIMEOUT
        )
        return _timestamp_value(pending["last_observed_at"]) + timeout

    def _finalize_expired(self, state_value: BridgeState) -> int:
        now = self.clock()
        if now.tzinfo is None or now.utcoffset() is None:
            raise BridgeDataError("bridge clock must return an offset-aware timestamp")
        expired = [
            event_id
            for event_id, pending in state_value["pending"].items()
            if self._pending_deadline(pending) <= now
        ]
        for event_id in expired:
            self._finalize(state_value, event_id)
        return len(expired)

    def _apply_event(
        self,
        state_value: BridgeState,
        event: JsonObject,
        sequence: int,
    ) -> None:
        event_type = event.get("type")
        payload_value = event.get("payload")
        if not isinstance(payload_value, dict):
            raise BridgeDataError("event payload must be an object")
        payload = cast(JsonObject, payload_value)
        pending_by_event = state_value["pending"]

        if event_type == "thread.settled":
            thread_id = _require_string(payload.get("threadId"), "payload.threadId")
            self._finalize_thread(state_value, thread_id)
            return

        if event_type in {"run.created", "run.updated"}:
            thread_id = _require_string(payload.get("threadId"), "payload.threadId")
            run_id = _require_string(payload.get("id"), "payload.id")
            message_id = _require_string(
                payload.get("userMessageId"), "payload.userMessageId"
            )
            status = _require_string(payload.get("status"), "payload.status")
            for pending in pending_by_event.values():
                if pending["thread_id"] != thread_id:
                    continue
                if pending["user_message_id"] == message_id:
                    pending["turn_id"] = run_id
                if pending["turn_id"] == run_id:
                    self._observe(pending, event, payload)
            if status in {"completed", "interrupted", "failed", "cancelled", "rolled_back"}:
                # Steering can put several human messages in one V2 run.
                # Preserve every utterance, without guessing which ambiguous
                # assistant response belongs to which human message.
                for event_id, _ in self._pending_for_turn(
                    state_value, thread_id, run_id
                ):
                    self._finalize(state_value, event_id)
            return

        if event_type == "thread.turn-start-requested":
            thread_id = _require_string(payload.get("threadId"), "payload.threadId")
            message_id = _require_string(payload.get("messageId"), "payload.messageId")
            matches = [
                item
                for item in pending_by_event.values()
                if item["thread_id"] == thread_id
                and item["user_message_id"] == message_id
            ]
            if len(matches) == 1:
                matches[0]["turn_requested"] = True
                self._observe(matches[0], event, payload)
            return

        if event_type == "thread.turn-interrupt-requested":
            thread_id = _require_string(payload.get("threadId"), "payload.threadId")
            turn_value = payload.get("turnId")
            turn_id = (
                _require_string(turn_value, "payload.turnId")
                if turn_value is not None
                else state_value["active_turns"].get(thread_id)
            )
            if turn_id is not None:
                self._finalize_turn(state_value, thread_id, turn_id)
            return

        if event_type == "thread.session-set":
            thread_id = _require_string(payload.get("threadId"), "payload.threadId")
            session_value = payload.get("session")
            if not isinstance(session_value, dict):
                raise BridgeDataError("payload.session must be an object")
            session = cast(JsonObject, session_value)
            status = _require_string(session.get("status"), "payload.session.status")
            turn_value = session.get("activeTurnId")
            active_turn_id = (
                _require_string(turn_value, "payload.session.activeTurnId")
                if turn_value is not None
                else None
            )
            provider_value = session.get("providerName")
            provider = (
                _event_origin({"provider": provider_value}, "provider", self.provider)
                if provider_value is not None
                else None
            )
            if status in {"starting", "running"} and active_turn_id is not None:
                self._map_running_turn(
                    state_value,
                    thread_id=thread_id,
                    turn_id=active_turn_id,
                    provider=provider,
                    event=event,
                    payload=payload,
                )
                return
            if status in {"ready", "interrupted", "stopped", "error"}:
                terminal_turn = active_turn_id or state_value["active_turns"].get(
                    thread_id
                )
                if terminal_turn is not None:
                    matches = self._pending_for_turn(
                        state_value, thread_id, terminal_turn
                    )
                    if len(matches) == 1:
                        if provider is not None:
                            matches[0][1]["provider"] = provider
                        self._observe(matches[0][1], event, payload)
                    self._finalize_turn(state_value, thread_id, terminal_turn)
                _ = state_value["active_turns"].pop(thread_id, None)
            return

        if event_type != "thread.message-sent":
            return

        thread_id = _require_string(payload.get("threadId"), "payload.threadId")
        role = payload.get("role")
        if role == "user":
            event_id = _require_string(event.get("eventId"), "eventId")
            message_id = _require_string(payload.get("messageId"), "payload.messageId")
            occurred_at = payload.get("createdAt")
            if occurred_at is None:
                occurred_at = event.get("occurredAt")
            text = payload.get("text")
            if not isinstance(text, str):
                raise BridgeDataError("user message text must be a string")
            attachment_count, attachment_summaries = _attachment_metadata(
                payload.get("attachments")
            )
            if event_id in pending_by_event:
                raise BridgeDataError("duplicate pending user event identity")
            surface = _event_origin(event, "surface", self.surface)
            provider = _event_origin(event, "provider", self.provider)
            normalized_occurred_at = _require_timestamp(occurred_at, "occurred_at")
            activity_event_id = _activity_identity(surface, "event", event_id)
            manifest = state_value["source_manifest"]
            if activity_event_id not in manifest and len(manifest) >= MAX_SOURCE_MANIFEST:
                raise BridgeDataError("source manifest reached its 512-event audit bound")
            new_pending: PendingExchange = {
                "user_event_id": event_id,
                "thread_id": thread_id,
                "user_message_id": message_id,
                "source_sequence": sequence,
                "occurred_at": normalized_occurred_at,
                "surface": surface,
                "provider": provider,
                "user_text": text[:MAX_EXCERPT],
                "assistant_text": "",
                "assistant_message_ids": [],
                "attachment_count": attachment_count,
                "attachment_summaries": attachment_summaries,
                "turn_requested": False,
                # V2 may emit run.created before the initial message; queued
                # messages are bound later by run.userMessageId instead.
                "turn_id": (
                    _require_string(payload["turnId"], "payload.turnId")
                    if payload.get("turnId") is not None
                    else None
                ),
                # Keep occurred_at as source evidence, but start inactivity at
                # admission so an old backfill page can meet its following page.
                "last_observed_at": self._wait_frontier(
                    normalized_occurred_at, "occurred_at"
                ),
            }
            pending_by_event[event_id] = new_pending
            manifest[activity_event_id] = {
                "event_id": activity_event_id,
                "occurred_at": normalized_occurred_at,
            }
            return

        if role != "assistant":
            return
        turn_value = payload.get("turnId")
        if turn_value is None:
            return
        turn_id = _require_string(turn_value, "payload.turnId")
        matches = self._pending_for_turn(state_value, thread_id, turn_id)
        if len(matches) != 1:
            return
        current_pending = matches[0][1]
        text = payload.get("text")
        streaming = payload.get("streaming")
        if not isinstance(text, str) or not isinstance(streaming, bool):
            raise BridgeDataError("assistant message fields are malformed")
        self._observe(current_pending, event, payload)
        message_id = _require_string(payload.get("messageId"), "payload.messageId")
        message_ids = current_pending["assistant_message_ids"]
        if message_id not in message_ids:
            message_ids.append(message_id)
        if streaming:
            accumulated = current_pending["assistant_text"]
            current_pending["assistant_text"] = (accumulated + text)[:MAX_EXCERPT]
        elif text:
            accumulated = current_pending["assistant_text"]
            current_pending["assistant_text"] = (accumulated + text)[:MAX_EXCERPT]

    def _retry_ready(self, state_value: BridgeState) -> int:
        ready = state_value["ready"]
        captured = 0
        while ready:
            payload = ready[0]
            try:
                result = self.capture(payload)
                if result is False:
                    raise RuntimeError("capture callback rejected the payload")
            except Exception as error:
                # The payload reached the durable queue before this call.  Its
                # stable activity ID makes the next invocation idempotent even
                # if the remote write succeeded immediately before a crash.
                _atomic_state_write(self.state_path, state_value)
                raise CaptureDeferred(str(error)) from error
            captured_payload = ready.pop(0)
            event_id = _require_string(
                captured_payload.get("event_id"), "ready.event_id"
            )
            removed_manifest = state_value["source_manifest"].pop(event_id, None)
            if removed_manifest is None:
                raise BridgeDataError("capture ACK has no source manifest entry")
            _atomic_state_write(self.state_path, state_value)
            captured += 1
        return captured

    def _load_locked_state(self) -> tuple[int, BridgeState]:
        _require_private_directory(self.inbox, "activity inbox", create=True)
        _require_private_directory(
            self.state_path.parent, "bridge state parent", create=True
        )
        lock_path = self.state_path.with_name(self.state_path.name + ".lock")
        lock_descriptor = os.open(
            lock_path,
            os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | os.O_NOFOLLOW,
            0o600,
        )
        try:
            _require_private_file_details(os.fstat(lock_descriptor), "bridge state lock")
            fcntl.flock(lock_descriptor, fcntl.LOCK_EX)
            return lock_descriptor, _load_state(self.state_path)
        except BaseException:
            os.close(lock_descriptor)
            raise

    def _prospective_manifest_id(self, event: Mapping[str, object]) -> str | None:
        if event.get("type") != "thread.message-sent":
            return None
        payload_value = event.get("payload")
        if not isinstance(payload_value, dict):
            raise BridgeDataError("event payload must be an object")
        payload = cast(JsonObject, payload_value)
        if payload.get("role") != "user":
            return None
        event_id = _require_string(event.get("eventId"), "eventId")
        surface = _event_origin(event, "surface", self.surface)
        return _activity_identity(surface, "event", event_id)

    def _prepare_state(self, state_value: BridgeState) -> tuple[int, int, bool]:
        loaded: list[tuple[int, Path, JsonObject]] = []
        for path in self.inbox.glob("*.json"):
            event = _load_json_file(path)
            loaded.append((_event_sequence(event, path), path, event))
        loaded.sort(key=lambda item: (item[0], item[1].name))

        processed = 0
        more_input = False
        seen_batch: dict[int, str] = {}
        for sequence, path, event in loaded:
            fingerprint = json.dumps(
                event,
                ensure_ascii=False,
                allow_nan=False,
                sort_keys=True,
                separators=(",", ":"),
            )
            prior = seen_batch.get(sequence)
            if prior is not None and prior != fingerprint:
                raise BridgeDataError(
                    f"conflicting inbox entries share sequence {sequence}"
                )
            seen_batch[sequence] = fingerprint
            last_sequence = state_value["last_sequence"]
            if sequence > last_sequence:
                prospective_id = self._prospective_manifest_id(event)
                manifest = state_value["source_manifest"]
                if (
                    prospective_id is not None
                    and prospective_id not in manifest
                    and len(manifest) >= MAX_SOURCE_MANIFEST
                ):
                    more_input = True
                    break
                self._apply_event(state_value, event, sequence)
                state_value["last_sequence"] = sequence
                _atomic_state_write(self.state_path, state_value)
                processed += 1
            # A replayed file is safe to remove because a state with an
            # equal/later cursor is already durable.
            try:
                path.unlink()
            except FileNotFoundError:
                pass

        expired = self._finalize_expired(state_value)
        _atomic_state_write(self.state_path, state_value)
        return processed, expired, more_input

    def _inspection(
        self,
        state_value: BridgeState,
        *,
        raw_inbox_events: int,
        admitted_files: int = 0,
        expired_finalized: int = 0,
        more_input: bool = False,
    ) -> InspectionReport:
        manifest = sorted(
            state_value["source_manifest"].values(),
            key=lambda item: (item["occurred_at"], item["event_id"]),
        )
        deadlines = [
            self._pending_deadline(item) for item in state_value["pending"].values()
        ]
        next_deadline = min(deadlines).isoformat() if deadlines else None
        pending_count = len(state_value["pending"])
        ready_count = len(state_value["ready"])
        return InspectionReport(
            schema=INSPECTION_SCHEMA,
            has_work=bool(raw_inbox_events or pending_count or ready_count or manifest),
            source_events=[
                {"event_id": item["event_id"], "occurred_at": item["occurred_at"]}
                for item in manifest
            ],
            source_event_count=len(manifest),
            manifest_capacity=MAX_SOURCE_MANIFEST,
            manifest_complete=not (more_input or raw_inbox_events),
            more_input=more_input or raw_inbox_events > 0,
            pending_exchanges=pending_count,
            ready_count=ready_count,
            capture_actionable=ready_count > 0,
            raw_inbox_events=raw_inbox_events,
            admitted_files=admitted_files,
            expired_finalized=expired_finalized,
            next_pending_deadline=next_deadline,
        )

    def prepare_once(self) -> InspectionReport:
        lock_descriptor, state_value = self._load_locked_state()
        try:
            admitted, expired, more_input = self._prepare_state(state_value)
            raw_count = sum(1 for _ in self.inbox.glob("*.json"))
            return self._inspection(
                state_value,
                raw_inbox_events=raw_count,
                admitted_files=admitted,
                expired_finalized=expired,
                more_input=more_input,
            )
        finally:
            os.close(lock_descriptor)

    def inspect_once(self) -> InspectionReport:
        lock_descriptor, state_value = self._load_locked_state()
        try:
            raw_count = sum(1 for _ in self.inbox.glob("*.json"))
            return self._inspection(state_value, raw_inbox_events=raw_count)
        finally:
            os.close(lock_descriptor)

    def capture_once(self) -> RunReport:
        lock_descriptor, state_value = self._load_locked_state()
        try:
            captured = self._retry_ready(state_value)
            return RunReport(
                processed_files=0,
                captured_exchanges=captured,
                awaiting_completion=len(state_value["pending"]),
                ready_retries=len(state_value["ready"]),
                source_event_count=len(state_value["source_manifest"]),
                more_input=sum(1 for _ in self.inbox.glob("*.json")) > 0,
            )
        finally:
            os.close(lock_descriptor)

    def drain_once(self) -> RunReport:
        lock_descriptor, state_value = self._load_locked_state()
        try:
            processed, _expired, more_input = self._prepare_state(state_value)
            captured = self._retry_ready(state_value)
            return RunReport(
                processed_files=processed,
                captured_exchanges=captured,
                awaiting_completion=len(state_value["pending"]),
                ready_retries=len(state_value["ready"]),
                source_event_count=len(state_value["source_manifest"]),
                more_input=more_input,
            )
        finally:
            os.close(lock_descriptor)


@final
class SecondBrainCliCapture:
    """Typed ``activity.capture`` adapter used by the systemd oneshot."""

    def __init__(
        self,
        *,
        executable: Path,
        vault_root: Path,
        state_root: Path,
    ) -> None:
        self.command = [
            str(executable),
            "call",
            "--vault-root",
            str(vault_root),
            "--state-root",
            str(state_root),
        ]

    def __call__(self, arguments: JsonObject) -> JsonObject:
        event_id = _require_string(arguments.get("event_id"), "event_id")
        request_id = "t3-bridge:" + hashlib.sha256(event_id.encode("utf-8")).hexdigest()
        request = {
            "schema": REQUEST_SCHEMA,
            "request_id": request_id,
            "operation": "activity.capture",
            "arguments": arguments,
        }
        try:
            process = subprocess.run(
                self.command,
                input=json.dumps(request, ensure_ascii=False, allow_nan=False) + "\n",
                text=True,
                capture_output=True,
                timeout=60,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            raise CaptureDeferred("SecondBrain CLI is unavailable") from error
        try:
            decoded = cast(object, json.loads(process.stdout))
        except json.JSONDecodeError as error:
            raise CaptureDeferred("SecondBrain CLI returned malformed JSON") from error
        response = cast(JsonObject, decoded) if isinstance(decoded, dict) else None
        if (
            process.returncode != 0
            or response is None
            or response.get("ok") is not True
            or response.get("operation") != "activity.capture"
        ):
            detail = process.stderr.strip()
            if not detail and response is not None:
                error_value = response.get("error")
                if isinstance(error_value, dict):
                    error_object = cast(JsonObject, error_value)
                    code = error_object.get("code")
                    if isinstance(code, str):
                        detail = code
            raise CaptureDeferred(detail or "capture rejected")
        assert response is not None
        return response


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="reconstruct T3 exchanges and call typed SecondBrain activity capture"
    )
    _ = parser.add_argument("--inbox", required=True, type=Path)
    _ = parser.add_argument("--state", required=True, type=Path)
    _ = parser.add_argument("--secondbrain-cli", required=True, type=Path)
    _ = parser.add_argument("--vault-root", required=True, type=Path)
    _ = parser.add_argument("--secondbrain-state-root", required=True, type=Path)
    _ = parser.add_argument("--surface", default="t3")
    _ = parser.add_argument("--provider", default="codex")
    _ = parser.add_argument(
        "--mode",
        choices=("drain", "prepare", "capture", "inspect", "has-work"),
        default="drain",
    )
    return parser


@final
class CliNamespace(argparse.Namespace):
    inbox: Path
    state: Path
    secondbrain_cli: Path
    vault_root: Path
    secondbrain_state_root: Path
    surface: str
    provider: str
    mode: str

    def __init__(self) -> None:
        super().__init__()
        self.inbox = Path()
        self.state = Path()
        self.secondbrain_cli = Path()
        self.vault_root = Path()
        self.secondbrain_state_root = Path()
        self.surface = "t3"
        self.provider = "codex"
        self.mode = "drain"


def _parse_args(argv: list[str] | None) -> CliNamespace:
    return _parser().parse_args(argv, namespace=CliNamespace())


def _run_report_payload(report: RunReport) -> JsonObject:
    return {
        "processed_files": report.processed_files,
        "captured_exchanges": report.captured_exchanges,
        "awaiting_completion": report.awaiting_completion,
        "ready_retries": report.ready_retries,
        "source_event_count": report.source_event_count,
        "more_input": report.more_input,
    }


def _inspection_payload(report: InspectionReport) -> JsonObject:
    return {
        "schema": report.schema,
        "has_work": report.has_work,
        "source_events": report.source_events,
        "source_event_count": report.source_event_count,
        "manifest_capacity": report.manifest_capacity,
        "manifest_complete": report.manifest_complete,
        "more_input": report.more_input,
        "pending_exchanges": report.pending_exchanges,
        "ready_count": report.ready_count,
        "capture_actionable": report.capture_actionable,
        "raw_inbox_events": report.raw_inbox_events,
        "admitted_files": report.admitted_files,
        "expired_finalized": report.expired_finalized,
        "next_pending_deadline": report.next_pending_deadline,
    }


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    capture = SecondBrainCliCapture(
        executable=args.secondbrain_cli,
        vault_root=args.vault_root,
        state_root=args.secondbrain_state_root,
    )
    bridge = ActivityBridge(
        inbox=args.inbox,
        state_path=args.state,
        capture=capture,
        surface=args.surface,
        provider=args.provider,
    )
    try:
        if args.mode == "prepare":
            payload = _inspection_payload(bridge.prepare_once())
        elif args.mode == "capture":
            payload = _run_report_payload(bridge.capture_once())
        elif args.mode in {"inspect", "has-work"}:
            inspection = bridge.inspect_once()
            payload = _inspection_payload(inspection)
            if args.mode == "has-work" and not inspection.has_work:
                return 1
        else:
            payload = _run_report_payload(bridge.drain_once())
    except CaptureDeferred as error:
        _ = sys.stderr.write(f"t3-activity-bridge: capture deferred: {error}\n")
        return 75
    except (BridgeError, OSError) as error:
        _ = sys.stderr.write(f"t3-activity-bridge: {error}\n")
        return 65
    _ = sys.stdout.write(json.dumps(payload, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
