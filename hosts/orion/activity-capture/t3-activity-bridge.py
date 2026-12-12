#!/usr/bin/env python3
"""Drain replayable T3 orchestration events into SecondBrain activity capture.

The T3 exporter owns immutable JSON files.  This bridge owns only a private,
crash-safe reconstruction queue.  It never treats conversation as proof of
work, completion, or elapsed time; every reconstructed exchange enters the
typed activity boundary with the conservative ``ambiguous`` admission.
"""

from __future__ import annotations

import argparse
import contextlib
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from collections.abc import Callable, Iterator, Mapping
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import TypedDict, cast, final
from urllib.parse import quote
from zoneinfo import ZoneInfo

_SCRIPT_DIR = str(Path(__file__).resolve().parent)
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from private_io import (  # noqa: E402
    atomic_write_text,
    exclusive_lock,
    read_private_text,
    require_private_directory,
    serialize_json,
)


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


@dataclass(frozen=True)
class InboxRecord:
    event: JsonObject
    surface_override: object
    provider_override: object


@dataclass(frozen=True)
class ParsedUserMessage:
    event_id: str
    activity_event_id: str
    thread_id: str
    message_id: str
    occurred_at: str
    surface: str
    provider: str
    user_text: str
    attachment_count: int
    attachment_summaries: list[str]
    turn_id: str | None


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
AuditFn = Callable[[str, list[SourceManifestEntry]], JsonObject]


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


def _attachment_metadata(
    value: object, count_override: object = None
) -> tuple[int, list[str]]:
    if value is None:
        if count_override is not None:
            raise BridgeDataError("attachmentCount requires an attachments array")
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
    total_count = len(attachments)
    if count_override is not None:
        if (
            not isinstance(count_override, int)
            or isinstance(count_override, bool)
            or count_override < total_count
        ):
            raise BridgeDataError("attachmentCount must be an integer >= len(attachments)")
        total_count = count_override
    return total_count, summaries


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


def _parse_timestamp(value: object, field: str) -> dt.datetime:
    timestamp = _require_string(value, field)
    try:
        parsed = dt.datetime.fromisoformat(timestamp)
    except ValueError as error:
        raise BridgeDataError(f"{field} must be an ISO timestamp") from error
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise BridgeDataError(f"{field} must include a UTC offset")
    return parsed


def _require_timestamp(value: object, field: str) -> str:
    return _parse_timestamp(value, field).isoformat()


def _load_json_file(path: Path) -> InboxRecord:
    try:
        raw = read_private_text(
            path,
            f"inbox entry {path.name}",
            unreadable_message=f"cannot decode inbox entry: {path.name}",
            error_cls=BridgeDataError,
        )
        decoded = cast(object, json.loads(raw))
    except (FileNotFoundError, json.JSONDecodeError) as error:
        raise BridgeDataError(f"cannot decode inbox entry: {path.name}") from error
    if not isinstance(decoded, dict):
        raise BridgeDataError(f"inbox entry must contain one JSON object: {path.name}")
    value = cast(JsonObject, decoded)
    nested = value.get("event")
    if isinstance(nested, dict):
        event = dict(cast(JsonObject, nested))
        source = value.get("source")
        source_object = cast(JsonObject, source) if isinstance(source, dict) else None
        surface_override = value.get("surface")
        if surface_override is None and source_object is not None:
            surface_override = source_object.get("surface")
        provider_override = value.get("provider")
        if provider_override is None and source_object is not None:
            provider_override = source_object.get("provider")
        return InboxRecord(
            event=event,
            surface_override=surface_override,
            provider_override=provider_override,
        )
    return InboxRecord(
        event=value,
        surface_override=None,
        provider_override=None,
    )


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
        "surface": _validate_origin(item.get("surface"), "surface"),
        "provider": _validate_origin(item.get("provider"), "provider"),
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


def _load_state(path: Path, *, manifest_capacity: int = MAX_SOURCE_MANIFEST) -> BridgeState:
    try:
        raw = read_private_text(
            path,
            "bridge state",
            unreadable_message="cannot decode bridge state",
            error_cls=BridgeDataError,
        )
    except FileNotFoundError:
        return _default_state()
    try:
        decoded = cast(object, json.loads(raw))
    except json.JSONDecodeError as error:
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
    if len(manifest_object) > manifest_capacity:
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
    atomic_write_text(
        path,
        serialize_json(state_value),
        parent_label="bridge state parent",
        error_cls=BridgeDataError,
    )


def _event_sequence(event: Mapping[str, object], path: Path) -> int:
    sequence = event.get("sequence")
    if not isinstance(sequence, int) or isinstance(sequence, bool) or sequence < 1:
        raise BridgeDataError(f"event sequence is invalid: {path.name}")
    return sequence


def _validate_origin(value: object, field: str) -> str:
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


def _record_origin(record: InboxRecord, field: str, default: str) -> str:
    override = (
        record.surface_override if field == "surface" else record.provider_override
    )
    value = override if override is not None else record.event.get(field, default)
    return _validate_origin(value, field)


@final
class ActivityBridge:
    """One serialized, replay-safe drain of an immutable T3 event inbox."""

    def __init__(
        self,
        *,
        inbox: Path,
        state_path: Path,
        capture: Capture,
        lock_path: Path | None = None,
        surface: str = "t3",
        provider: str = "codex",
        manifest_capacity: int = MAX_SOURCE_MANIFEST,
        clock: Clock = _now,
    ) -> None:
        if manifest_capacity < 1:
            raise BridgeDataError("manifest capacity must be positive")
        self.inbox = inbox
        self.state_path = state_path
        self.lock_path = lock_path or state_path.with_name(state_path.name + ".lock")
        self.capture = capture
        self.surface = _validate_origin(surface, "surface")
        self.provider = _validate_origin(provider, "provider")
        self.manifest_capacity = manifest_capacity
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
            "now": self._now_aware().astimezone(KST).isoformat(timespec="seconds"),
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

    @staticmethod
    def _prune_active_turn(
        state_value: BridgeState, thread_id: str, turn_id: str
    ) -> None:
        active_turns = state_value["active_turns"]
        if active_turns.get(thread_id) != turn_id:
            return
        if not ActivityBridge._pending_for_turn(state_value, thread_id, turn_id):
            _ = active_turns.pop(thread_id, None)

    def _finalize(self, state_value: BridgeState, user_event_id: str) -> None:
        pending_by_event = state_value["pending"]
        ready = state_value["ready"]
        pending = pending_by_event.pop(user_event_id, None)
        if pending is None:
            return
        turn_id = pending["turn_id"]
        if turn_id is not None:
            self._prune_active_turn(state_value, pending["thread_id"], turn_id)
        ready.append(self._capture_payload(pending))

    def _now_aware(self) -> dt.datetime:
        now = self.clock()
        if now.tzinfo is None or now.utcoffset() is None:
            raise BridgeDataError(
                "bridge clock must return an offset-aware timestamp"
            )
        return now

    def _wait_frontier(self, value: object, field: str) -> str:
        observed_at = _parse_timestamp(value, field)
        admitted_at = self._now_aware()
        if admitted_at > observed_at:
            return admitted_at.isoformat(timespec="seconds")
        return observed_at.isoformat()

    def _observe(
        self,
        pending: PendingExchange,
        event: Mapping[str, object],
        payload: Mapping[str, object],
    ) -> None:
        observed_value = payload.get("updatedAt")
        if observed_value is None:
            observed_value = event.get("occurredAt")
        observed = self._wait_frontier(observed_value, "observed_at")
        if _parse_timestamp(observed, "observed_at") > _parse_timestamp(
            pending["last_observed_at"], "last_observed_at"
        ):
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
        return _parse_timestamp(pending["last_observed_at"], "last_observed_at") + timeout

    def _finalize_expired(self, state_value: BridgeState) -> int:
        now = self._now_aware()
        expired = [
            event_id
            for event_id, pending in state_value["pending"].items()
            if self._pending_deadline(pending) <= now
        ]
        for event_id in expired:
            self._finalize(state_value, event_id)
        return len(expired)

    def _parse_user_message(self, record: InboxRecord) -> ParsedUserMessage | None:
        event = record.event
        if event.get("type") != "thread.message-sent":
            return None
        payload_value = event.get("payload")
        if not isinstance(payload_value, dict):
            raise BridgeDataError("event payload must be an object")
        payload = cast(JsonObject, payload_value)
        if payload.get("role") != "user":
            return None
        event_id = _require_string(event.get("eventId"), "eventId")
        surface = _record_origin(record, "surface", self.surface)
        provider = _record_origin(record, "provider", self.provider)
        thread_id = _require_string(payload.get("threadId"), "payload.threadId")
        message_id = _require_string(payload.get("messageId"), "payload.messageId")
        occurred_at = payload.get("createdAt")
        if occurred_at is None:
            occurred_at = event.get("occurredAt")
        normalized_occurred_at = _require_timestamp(occurred_at, "occurred_at")
        text = payload.get("text")
        if not isinstance(text, str):
            raise BridgeDataError("user message text must be a string")
        attachment_count, attachment_summaries = _attachment_metadata(
            payload.get("attachments"), payload.get("attachmentCount")
        )
        turn_value = payload.get("turnId")
        turn_id = (
            _require_string(turn_value, "payload.turnId")
            if turn_value is not None
            else None
        )
        return ParsedUserMessage(
            event_id=event_id,
            activity_event_id=_activity_identity(surface, "event", event_id),
            thread_id=thread_id,
            message_id=message_id,
            occurred_at=normalized_occurred_at,
            surface=surface,
            provider=provider,
            user_text=text[:MAX_EXCERPT],
            attachment_count=attachment_count,
            attachment_summaries=attachment_summaries,
            turn_id=turn_id,
        )

    def _apply_run_event(
        self,
        state_value: BridgeState,
        event: Mapping[str, object],
        payload: JsonObject,
    ) -> None:
        thread_id = _require_string(payload.get("threadId"), "payload.threadId")
        run_id = _require_string(payload.get("id"), "payload.id")
        message_id = _require_string(
            payload.get("userMessageId"), "payload.userMessageId"
        )
        status = _require_string(payload.get("status"), "payload.status")
        provider_value = payload.get("providerInstanceId")
        provider = (
            _validate_origin(provider_value, "provider")
            if provider_value is not None
            else None
        )
        rebound_from: set[str] = set()
        for pending in state_value["pending"].values():
            if pending["thread_id"] != thread_id:
                continue
            if pending["user_message_id"] == message_id:
                previous_turn_id = pending["turn_id"]
                if previous_turn_id is not None and previous_turn_id != run_id:
                    rebound_from.add(previous_turn_id)
                pending["turn_id"] = run_id
            if pending["turn_id"] == run_id:
                if provider is not None:
                    pending["provider"] = provider
                self._observe(pending, event, payload)
        for previous_turn_id in rebound_from:
            self._prune_active_turn(state_value, thread_id, previous_turn_id)
        if status in {"completed", "interrupted", "failed", "cancelled", "rolled_back"}:
            # Steering can put several human messages in one V2 run.
            # Preserve every utterance, without guessing which ambiguous
            # assistant response belongs to which human message.
            for event_id, _ in self._pending_for_turn(state_value, thread_id, run_id):
                self._finalize(state_value, event_id)

    def _apply_turn_start(
        self,
        state_value: BridgeState,
        event: Mapping[str, object],
        payload: JsonObject,
    ) -> None:
        thread_id = _require_string(payload.get("threadId"), "payload.threadId")
        message_id = _require_string(payload.get("messageId"), "payload.messageId")
        matches = [
            item
            for item in state_value["pending"].values()
            if item["thread_id"] == thread_id and item["user_message_id"] == message_id
        ]
        if len(matches) == 1:
            matches[0]["turn_requested"] = True
            self._observe(matches[0], event, payload)

    def _apply_turn_interrupt(
        self,
        state_value: BridgeState,
        payload: JsonObject,
    ) -> None:
        thread_id = _require_string(payload.get("threadId"), "payload.threadId")
        turn_value = payload.get("turnId")
        turn_id = (
            _require_string(turn_value, "payload.turnId")
            if turn_value is not None
            else state_value["active_turns"].get(thread_id)
        )
        if turn_id is not None:
            matches = self._pending_for_turn(state_value, thread_id, turn_id)
            if len(matches) == 1:
                self._finalize(state_value, matches[0][0])

    def _apply_session_set(
        self,
        state_value: BridgeState,
        event: Mapping[str, object],
        payload: JsonObject,
    ) -> None:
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
            _validate_origin(provider_value, "provider")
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
            terminal_turn = active_turn_id or state_value["active_turns"].get(thread_id)
            if terminal_turn is not None:
                matches = self._pending_for_turn(state_value, thread_id, terminal_turn)
                if len(matches) == 1:
                    if provider is not None:
                        matches[0][1]["provider"] = provider
                    self._observe(matches[0][1], event, payload)
                    self._finalize(state_value, matches[0][0])
            _ = state_value["active_turns"].pop(thread_id, None)

    def _admit_user_message(
        self,
        state_value: BridgeState,
        message: ParsedUserMessage,
        sequence: int,
    ) -> None:
        pending_by_event = state_value["pending"]
        manifest = state_value["source_manifest"]
        if (
            message.event_id in pending_by_event
            or message.activity_event_id in manifest
        ):
            raise BridgeDataError("duplicate active event identity")
        pending_by_event[message.event_id] = {
            "user_event_id": message.event_id,
            "thread_id": message.thread_id,
            "user_message_id": message.message_id,
            "source_sequence": sequence,
            "occurred_at": message.occurred_at,
            "surface": message.surface,
            "provider": message.provider,
            "user_text": message.user_text,
            "assistant_text": "",
            "assistant_message_ids": [],
            "attachment_count": message.attachment_count,
            "attachment_summaries": message.attachment_summaries,
            "turn_requested": False,
            # V2 may emit run.created before the initial message; queued
            # messages are bound later by run.userMessageId instead.
            "turn_id": message.turn_id,
            # Keep occurred_at as source evidence, but start inactivity at
            # admission so an old backfill page can meet its following page.
            "last_observed_at": self._wait_frontier(message.occurred_at, "occurred_at"),
        }
        manifest[message.activity_event_id] = {
            "event_id": message.activity_event_id,
            "occurred_at": message.occurred_at,
        }

    def _apply_assistant_message(
        self,
        state_value: BridgeState,
        event: Mapping[str, object],
        payload: JsonObject,
    ) -> None:
        thread_id = _require_string(payload.get("threadId"), "payload.threadId")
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
        if streaming or text:
            accumulated = current_pending["assistant_text"]
            current_pending["assistant_text"] = (accumulated + text)[:MAX_EXCERPT]

    def _apply_event(
        self,
        state_value: BridgeState,
        record: InboxRecord,
        sequence: int,
        *,
        user_message: ParsedUserMessage | None,
    ) -> None:
        event = record.event
        event_type = event.get("type")
        payload_value = event.get("payload")
        if not isinstance(payload_value, dict):
            raise BridgeDataError("event payload must be an object")
        payload = cast(JsonObject, payload_value)

        if event_type == "thread.settled":
            thread_id = _require_string(payload.get("threadId"), "payload.threadId")
            self._finalize_thread(state_value, thread_id)
        elif event_type in {"run.created", "run.updated"}:
            self._apply_run_event(state_value, event, payload)
        elif event_type == "thread.turn-start-requested":
            self._apply_turn_start(state_value, event, payload)
        elif event_type == "thread.turn-interrupt-requested":
            self._apply_turn_interrupt(state_value, payload)
        elif event_type == "thread.session-set":
            self._apply_session_set(state_value, event, payload)
        elif event_type == "thread.message-sent":
            if user_message is not None:
                self._admit_user_message(state_value, user_message, sequence)
            elif payload.get("role") == "assistant":
                self._apply_assistant_message(state_value, event, payload)

    def _retry_ready(self, state_value: BridgeState) -> int:
        ready = state_value["ready"]
        captured = 0
        while ready:
            payload = ready[0]
            try:
                result = self.capture(payload)
                if result is False:
                    raise CaptureDeferred("capture callback rejected the payload")
            except (BridgeDataError, CaptureDeferred):
                raise
            except (OSError, RuntimeError) as error:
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

    @contextlib.contextmanager
    def _locked_state(self) -> Iterator[BridgeState]:
        require_private_directory(
            self.inbox, "activity inbox", create=True, error_cls=BridgeDataError
        )
        require_private_directory(
            self.state_path.parent,
            "bridge state parent",
            create=True,
            error_cls=BridgeDataError,
        )
        with exclusive_lock(
            self.lock_path,
            label="bridge state lock",
            create_parent=True,
            error_cls=BridgeDataError,
        ):
            yield _load_state(
                self.state_path, manifest_capacity=self.manifest_capacity
            )

    def _prepare_state(self, state_value: BridgeState) -> tuple[int, int, bool]:
        loaded: list[tuple[int, Path, InboxRecord]] = []
        for path in self.inbox.glob("*.json"):
            record = _load_json_file(path)
            loaded.append((_event_sequence(record.event, path), path, record))
        loaded.sort(key=lambda item: (item[0], item[1].name))

        processed = 0
        more_input = False
        unlink_paths: list[Path] = []
        seen_batch: dict[int, str] = {}
        for sequence, path, record in loaded:
            fingerprint = serialize_json(
                {
                    "event": record.event,
                    "surface": record.surface_override,
                    "provider": record.provider_override,
                }
            )
            prior = seen_batch.get(sequence)
            if prior is not None and prior != fingerprint:
                raise BridgeDataError(
                    f"conflicting inbox entries share sequence {sequence}"
                )
            seen_batch[sequence] = fingerprint
            if sequence > state_value["last_sequence"]:
                user_message = self._parse_user_message(record)
                manifest = state_value["source_manifest"]
                if user_message is not None:
                    if user_message.activity_event_id in manifest:
                        raise BridgeDataError("duplicate active event identity")
                    if len(manifest) >= self.manifest_capacity:
                        more_input = True
                        break
                self._apply_event(
                    state_value, record, sequence, user_message=user_message
                )
                state_value["last_sequence"] = sequence
                processed += 1
            unlink_paths.append(path)

        expired = self._finalize_expired(state_value)
        if processed > 0 or expired > 0 or not self.state_path.exists():
            _atomic_state_write(self.state_path, state_value)
        # Unlink only after the updated cursor is durably renamed onto disk;
        # a crash before that leaves state untouched and inbox intact.
        for path in unlink_paths:
            path.unlink(missing_ok=True)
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
            manifest_capacity=self.manifest_capacity,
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
        with self._locked_state() as state_value:
            admitted, expired, more_input = self._prepare_state(state_value)
            raw_count = sum(1 for _ in self.inbox.glob("*.json"))
            return self._inspection(
                state_value,
                raw_inbox_events=raw_count,
                admitted_files=admitted,
                expired_finalized=expired,
                more_input=more_input,
            )

    def inspect_once(self) -> InspectionReport:
        with self._locked_state() as state_value:
            raw_count = sum(1 for _ in self.inbox.glob("*.json"))
            return self._inspection(state_value, raw_inbox_events=raw_count)

    def capture_once(self) -> RunReport:
        with self._locked_state() as state_value:
            captured = self._retry_ready(state_value)
            return RunReport(
                processed_files=0,
                captured_exchanges=captured,
                awaiting_completion=len(state_value["pending"]),
                ready_retries=len(state_value["ready"]),
                source_event_count=len(state_value["source_manifest"]),
                more_input=sum(1 for _ in self.inbox.glob("*.json")) > 0,
            )

    def drain_once(self) -> RunReport:
        with self._locked_state() as state_value:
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


def _validate_audit_response(response: JsonObject) -> JsonObject:
    result = response.get("result")
    result_obj = cast(JsonObject, result) if isinstance(result, dict) else None
    if (
        response.get("ok") is not True
        or response.get("operation") != "activity.audit"
        or result_obj is None
        or result_obj.get("status") != "audited"
        or not isinstance(result_obj.get("checked_owners"), list)
        or not isinstance(result_obj.get("attention_owners"), list)
        or not isinstance(result_obj.get("capture_gap_owners"), list)
        or not isinstance(result_obj.get("synthesis_stale_owners"), list)
        or not isinstance(result_obj.get("attention_owner_count"), int)
        or isinstance(result_obj.get("attention_owner_count"), bool)
        or not isinstance(result_obj.get("attention_owners_truncated"), bool)
    ):
        raise BridgeError("SecondBrain activity.audit response violated contract")
    return response


@final
class SecondBrainCliCapture:
    """Typed ``activity.capture`` and ``activity.audit`` adapter for SecondBrain."""

    def __init__(
        self,
        *,
        executable: Path,
        vault_root: Path,
        state_root: Path,
        clock: Clock = _now,
    ) -> None:
        self.command = [
            str(executable),
            "call",
            "--vault-root",
            str(vault_root),
            "--state-root",
            str(state_root),
        ]
        self.clock = clock

    def _invoke(self, request: JsonObject) -> tuple[subprocess.CompletedProcess[str], JsonObject | None]:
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
        except json.JSONDecodeError:
            return process, None
        return process, cast(JsonObject, decoded) if isinstance(decoded, dict) else None

    def __call__(self, arguments: JsonObject) -> JsonObject:
        event_id = _require_string(arguments.get("event_id"), "event_id")
        request_id = "t3-bridge:" + hashlib.sha256(event_id.encode("utf-8")).hexdigest()
        request: JsonObject = {
            "schema": REQUEST_SCHEMA,
            "request_id": request_id,
            "operation": "activity.capture",
            "arguments": arguments,
        }
        process, response = self._invoke(request)
        if response is None:
            raise CaptureDeferred("SecondBrain CLI returned malformed JSON")
        if (
            process.returncode != 0
            or response.get("ok") is not True
            or response.get("operation") != "activity.capture"
        ):
            detail = process.stderr.strip()
            if not detail:
                error_value = response.get("error")
                if isinstance(error_value, dict):
                    error_object = cast(JsonObject, error_value)
                    code = error_object.get("code")
                    if isinstance(code, str):
                        detail = code
            raise CaptureDeferred(detail or "capture rejected")
        return response

    def audit(
        self, phase: str, source_events: list[SourceManifestEntry]
    ) -> JsonObject:
        audit_id = f"orion-activity:{phase}:{os.getpid()}:{time.time_ns()}"
        audit_now = self.clock().astimezone(KST).isoformat(timespec="seconds")
        request: JsonObject = {
            "schema": REQUEST_SCHEMA,
            "request_id": f"activity-audit-call-{audit_id}",
            "operation": "activity.audit",
            "arguments": {
                "audit_id": audit_id,
                "source": "t3",
                "source_events": source_events,
                "now": audit_now,
                "timezone": "Asia/Seoul",
            },
        }
        process, response = self._invoke(request)
        if process.returncode != 0 or response is None:
            detail = process.stderr.strip() or f"exit {process.returncode}"
            raise BridgeError(f"SecondBrain activity.audit failed ({detail})")
        return _validate_audit_response(response)


def run_bounded_capture(
    bridge: ActivityBridge,
    *,
    audit_fn: AuditFn,
    max_batches: int = 4,
    preflight_fn: Callable[[], None] | None = None,
) -> tuple[int, JsonObject]:
    """Run at most ``max_batches`` prepare/audit/capture/inspect iterations."""
    if max_batches < 1:
        raise BridgeDataError("max_batches must be positive")
    batch_count = 0
    captured_total = 0
    preflight_done = False

    while batch_count < max_batches:
        pre_inspection = bridge.prepare_once()
        if not pre_inspection.capture_actionable and not pre_inspection.more_input:
            return 0, {
                "status": "captured" if captured_total > 0 else "prepared",
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(pre_inspection),
            }

        if not preflight_done and preflight_fn is not None:
            preflight_fn()
            preflight_done = True
        _ = audit_fn(f"pre-capture-{batch_count}", pre_inspection.source_events)

        deferred = False
        captured_this = 0
        try:
            capture_report = bridge.capture_once()
            captured_this = capture_report.captured_exchanges
        except CaptureDeferred:
            deferred = True

        post_inspection = bridge.inspect_once()
        post_audit = audit_fn(
            f"post-capture-{batch_count}", post_inspection.source_events
        )
        if deferred:
            return 75, post_audit

        captured_total += captured_this
        batch_count += 1
        if not post_inspection.more_input and not post_inspection.capture_actionable:
            return 0, {
                "status": "captured",
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(post_inspection),
            }
        if captured_this == 0:
            # A full batch of still-active pending exchanges cannot make room
            # for later input yet. Preserve it for the bounded retry timer.
            return 75, post_audit

    final_inspection = bridge.inspect_once()
    if final_inspection.more_input or final_inspection.capture_actionable:
        return 75, asdict(final_inspection)
    return 0, {
        "status": "captured",
        "batches": batch_count,
        "captured_exchanges": captured_total,
        "inspection": asdict(final_inspection),
    }


@final
class CliNamespace(argparse.Namespace):
    inbox: Path
    state: Path
    lock: Path | None
    secondbrain_cli: Path
    vault_root: Path
    secondbrain_state_root: Path
    surface: str
    provider: str
    manifest_capacity: int
    mode: str
    audit_phase: str
    max_batches: int
    preflight_cmd: Path | None

    def __init__(self) -> None:
        super().__init__()
        self.inbox = Path()
        self.state = Path()
        self.lock = None
        self.secondbrain_cli = Path()
        self.vault_root = Path()
        self.secondbrain_state_root = Path()
        self.surface = "t3"
        self.provider = "codex"
        self.manifest_capacity = MAX_SOURCE_MANIFEST
        self.mode = "drain"
        self.audit_phase = "inspect"
        self.max_batches = 4
        self.preflight_cmd = None


def _parse_args(argv: list[str] | None) -> CliNamespace:
    parser = argparse.ArgumentParser(
        description="reconstruct T3 exchanges and call typed SecondBrain activity capture"
    )
    _ = parser.add_argument("--inbox", required=True, type=Path)
    _ = parser.add_argument("--state", required=True, type=Path)
    _ = parser.add_argument("--lock", type=Path, default=None)
    _ = parser.add_argument("--secondbrain-cli", required=True, type=Path)
    _ = parser.add_argument("--vault-root", required=True, type=Path)
    _ = parser.add_argument("--secondbrain-state-root", required=True, type=Path)
    _ = parser.add_argument("--surface", default="t3")
    _ = parser.add_argument("--provider", default="codex")
    _ = parser.add_argument(
        "--manifest-capacity", type=int, default=MAX_SOURCE_MANIFEST
    )
    _ = parser.add_argument(
        "--mode",
        choices=(
            "drain",
            "prepare",
            "capture",
            "inspect",
            "has-work",
            "audit",
            "run-capture",
        ),
        default="drain",
    )
    _ = parser.add_argument("--audit-phase", default="inspect")
    _ = parser.add_argument("--max-batches", type=int, default=4)
    _ = parser.add_argument("--preflight-cmd", type=Path, default=None)
    return parser.parse_args(argv, namespace=CliNamespace())


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    capture = SecondBrainCliCapture(
        executable=args.secondbrain_cli,
        vault_root=args.vault_root,
        state_root=args.secondbrain_state_root,
    )
    try:
        bridge = ActivityBridge(
            inbox=args.inbox,
            state_path=args.state,
            lock_path=args.lock,
            capture=capture,
            surface=args.surface,
            provider=args.provider,
            manifest_capacity=args.manifest_capacity,
        )
        if args.mode == "prepare":
            payload: JsonObject = asdict(bridge.prepare_once())
        elif args.mode == "capture":
            payload = asdict(bridge.capture_once())
        elif args.mode in {"inspect", "has-work"}:
            inspection = bridge.inspect_once()
            if args.mode == "has-work" and not inspection.has_work:
                return 1
            payload = asdict(inspection)
        elif args.mode == "audit":
            inspection = bridge.inspect_once()
            payload = capture.audit(args.audit_phase, inspection.source_events)
        elif args.mode == "run-capture":
            preflight_fn: Callable[[], None] | None = None
            if args.preflight_cmd is not None:
                preflight_path = args.preflight_cmd

                def _run_preflight() -> None:
                    proc = subprocess.run([str(preflight_path)], check=False)
                    if proc.returncode != 0:
                        raise SystemExit(proc.returncode)

                preflight_fn = _run_preflight
            exit_code, payload = run_bounded_capture(
                bridge,
                audit_fn=capture.audit,
                max_batches=args.max_batches,
                preflight_fn=preflight_fn,
            )
            stream = sys.stdout if exit_code == 0 else sys.stderr
            _ = stream.write(json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n")
            return exit_code
        else:
            payload = asdict(bridge.drain_once())
    except CaptureDeferred as error:
        _ = sys.stderr.write(f"t3-activity-bridge: capture deferred: {error}\n")
        return 75
    except (BridgeError, OSError) as error:
        _ = sys.stderr.write(f"t3-activity-bridge: {error}\n")
        # systemd treats ExecCondition 1..254 as a clean skip; exit 255 in
        # has-work mode so corrupt or unsafe state fails the unit visibly.
        return 255 if args.mode == "has-work" else 65
    _ = sys.stdout.write(json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
