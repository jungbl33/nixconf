#!/usr/bin/env python3
"""Pure domain state, typed event parsing, and capture payload construction for T3 activity bridge."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import re
from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import TypedDict, assert_never, cast
from urllib.parse import quote
from zoneinfo import ZoneInfo

STATE_SCHEMA = "t3.activity-bridge-state.v2"
KST = ZoneInfo("Asia/Seoul")
PORTABLE_ID = re.compile(r"^[A-Za-z0-9._:@/+~-]{1,180}$")
MAX_EXCERPT = 600
MAX_ATTACHMENT_SUMMARIES = 8
MAX_SOURCE_MANIFEST = 512
MAX_CAPTURE_ATTEMPTS = 5
PERMANENT_CAPTURE_ERRORS = {
    "INVALID_ARGUMENT": 2,
    "INVALID_TIMESTAMP": 2,
    "INVALID_TIMEZONE": 2,
    "INVALID_ACTIVITY_ID": 2,
    "INVALID_ACTIVITY_ADMISSION": 2,
    "INVALID_ACTIVITY_EVIDENCE": 2,
    "ACTIVITY_EVENT_ID_CONFLICT": 4,
}
UNBOUND_PENDING_TIMEOUT = dt.timedelta(minutes=30)
BOUND_PENDING_TIMEOUT = dt.timedelta(hours=12)

JsonObject = dict[str, object]


class BridgeError(RuntimeError):
    """Base class for a local bridge boundary failure."""


class BridgeDataError(BridgeError):
    """An inbox event or private state file violated the bridge contract."""


class CaptureDeferred(BridgeError):
    """A capture failed after its retry payload was durably preserved."""

    def __init__(self, message: str, *, captured_count: int = 0) -> None:
        super().__init__(message)
        self.captured_count = captured_count


class CaptureRejected(BridgeError):
    """A correlated, permanent rejection of this specific payload."""

    def __init__(self, code: str) -> None:
        super().__init__("capture requires repair")
        self.code = code


class SourceManifestEntry(TypedDict):
    event_id: str
    occurred_at: str


@dataclass(frozen=True)
class ReadyCapture:
    event_id: str
    occurred_at: str
    payload: JsonObject


@dataclass(frozen=True)
class Retry:
    attempts: int
    retry_at: dt.datetime


@dataclass(frozen=True)
class QuarantinedCapture:
    capture: ReadyCapture
    attempts: int
    reason: str


@dataclass(frozen=True)
class PendingRunHint:
    thread_id: str
    run_id: str
    user_message_id: str
    provider: str
    observed_sequence: int

    def to_json(self) -> JsonObject:
        return {
            "thread_id": self.thread_id,
            "run_id": self.run_id,
            "user_message_id": self.user_message_id,
            "provider": self.provider,
            "observed_sequence": self.observed_sequence,
        }

    @classmethod
    def from_json(cls, value: object, last_sequence: int) -> PendingRunHint:
        if not isinstance(value, dict):
            raise BridgeDataError("pending run provider hint is malformed")
        item = cast(JsonObject, value)
        # Older v2 hints have no observation order. Evict those first.
        observed = item.get("observed_sequence", 0)
        if type(observed) is not int or not 0 <= observed <= last_sequence:
            raise BridgeDataError("invalid provider observation sequence")
        return cls(
            thread_id=require_string(item.get("thread_id"), "run_hint.thread_id"),
            run_id=require_string(item.get("run_id"), "run_hint.run_id"),
            user_message_id=require_string(
                item.get("user_message_id"), "run_hint.user_message_id"
            ),
            provider=validate_origin(item.get("provider"), "provider"),
            observed_sequence=observed,
        )


@dataclass(frozen=True)
class InboxRecord:
    event: JsonObject
    surface_override: object
    provider_override: object


@dataclass(frozen=True)
class UserMessageEvent:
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


@dataclass(frozen=True)
class AssistantMessageEvent:
    thread_id: str
    turn_id: str
    message_id: str
    text: str
    streaming: bool
    observed_at: dt.datetime


@dataclass(frozen=True)
class RunEvent:
    thread_id: str
    run_id: str
    user_message_id: str
    status: str
    provider: str | None
    promoted_to: str | None
    observed_at: dt.datetime


@dataclass(frozen=True)
class TurnStartEvent:
    thread_id: str
    message_id: str
    observed_at: dt.datetime


@dataclass(frozen=True)
class TurnInterruptEvent:
    thread_id: str
    turn_id: str | None


@dataclass(frozen=True)
class SessionSetEvent:
    thread_id: str
    status: str
    active_turn_id: str | None
    provider: str | None
    observed_at: dt.datetime


@dataclass(frozen=True)
class ThreadSettledEvent:
    thread_id: str


@dataclass(frozen=True)
class IgnoredEvent:
    pass


BridgeEvent = (
    UserMessageEvent
    | AssistantMessageEvent
    | RunEvent
    | TurnStartEvent
    | TurnInterruptEvent
    | SessionSetEvent
    | ThreadSettledEvent
    | IgnoredEvent
)


def _single_line(value: str, *, limit: int) -> str:
    collapsed = " ".join(value.split())
    return _marker_safe(collapsed)[:limit].rstrip()


def _marker_safe(value: str) -> str:
    return re.sub(r"<!-- secondbrain:", "<!-- second-brain:", value, flags=re.I)


def _safe_excerpt(value: str) -> str:
    # Activity markers are parser-owned; conversational text cannot introduce
    # one even inside a bounded excerpt.
    return _single_line(value, limit=MAX_EXCERPT)


def _portable_fragment(value: str) -> str:
    if PORTABLE_ID.fullmatch(value):
        return value
    return "sha256-" + hashlib.sha256(value.encode("utf-8")).hexdigest()


def _source_token(value: str) -> str:
    encoded = quote(value, safe="._:@+~-")
    if len(encoded) <= 120:
        return encoded
    return "sha256-" + hashlib.sha256(value.encode("utf-8")).hexdigest()


def activity_identity(surface: str, kind: str, raw_event_id: str) -> str:
    namespace = _portable_fragment(surface)
    candidate = f"{namespace}:{kind}:{_portable_fragment(raw_event_id)}"
    if len(candidate) <= 240:
        return candidate
    digest = hashlib.sha256(raw_event_id.encode("utf-8")).hexdigest()
    return f"{namespace}:{kind}:sha256-{digest}"


def require_string(value: object, field: str) -> str:
    if not isinstance(value, str) or not value:
        raise BridgeDataError(f"{field} must be a non-empty string")
    return value


def parse_timestamp(value: object, field: str) -> dt.datetime:
    timestamp = require_string(value, field)
    try:
        parsed = dt.datetime.fromisoformat(timestamp)
    except ValueError as error:
        raise BridgeDataError(f"{field} must be an ISO timestamp") from error
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise BridgeDataError(f"{field} must include a UTC offset")
    return parsed


def require_timestamp(value: object, field: str) -> str:
    return parse_timestamp(value, field).isoformat()


def validate_origin(value: object, field: str) -> str:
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
    return validate_origin(value, field)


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
            require_string(attachment.get("type"), "attachment.type"),
            limit=50,
        )
        name = _single_line(
            require_string(attachment.get("name"), "attachment.name"),
            limit=120,
        )
        mime_type = _single_line(
            require_string(attachment.get("mimeType"), "attachment.mimeType"),
            limit=100,
        )
        if index < MAX_ATTACHMENT_SUMMARIES:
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


def _observed_timestamp(
    event: Mapping[str, object], payload: Mapping[str, object]
) -> dt.datetime:
    observed_value = payload.get("updatedAt")
    if observed_value is None:
        observed_value = event.get("occurredAt")
    return parse_timestamp(observed_value, "observed_at")


def _wait_frontier(observed_at: dt.datetime, now: dt.datetime) -> dt.datetime:
    admitted = now.replace(microsecond=0)
    return admitted if admitted > observed_at else observed_at


def decode_inbox_record(raw: str, *, entry_name: str) -> tuple[int, InboxRecord, str]:
    """Decode one inbox JSON envelope into (sequence, InboxRecord, conflict_fingerprint)."""
    try:
        decoded = cast(object, json.loads(raw))
    except (ValueError, RecursionError) as error:
        raise BridgeDataError(f"cannot decode inbox entry: {entry_name}") from error
    if not isinstance(decoded, dict):
        raise BridgeDataError(f"inbox entry must contain one JSON object: {entry_name}")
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
        record = InboxRecord(
            event=event,
            surface_override=surface_override,
            provider_override=provider_override,
        )
    else:
        record = InboxRecord(
            event=value,
            surface_override=None,
            provider_override=None,
        )
    sequence = record.event.get("sequence")
    if not isinstance(sequence, int) or isinstance(sequence, bool) or sequence < 1:
        raise BridgeDataError(f"event sequence is invalid: {entry_name}")
    fingerprint = json.dumps(
        {
            "event": record.event,
            "surface": record.surface_override,
            "provider": record.provider_override,
        },
        ensure_ascii=False,
        allow_nan=False,
        sort_keys=True,
        separators=(",", ":"),
    )
    return sequence, record, fingerprint


def parse_inbox_event(
    record: InboxRecord,
    *,
    default_surface: str,
    default_provider: str,
) -> BridgeEvent:
    """Validate and parse one raw inbox record into a closed domain event union."""
    event = record.event
    event_type = event.get("type")
    if not isinstance(event_type, str):
        raise BridgeDataError("event type must be a string")
    payload_value = event.get("payload")
    if not isinstance(payload_value, dict):
        raise BridgeDataError("event payload must be an object")
    payload = cast(JsonObject, payload_value)

    if event_type == "thread.settled":
        return ThreadSettledEvent(
            thread_id=require_string(payload.get("threadId"), "payload.threadId")
        )

    if event_type in {"run.created", "run.updated"}:
        promoted_to = payload.get("promotedToRunId")
        if promoted_to is not None:
            promoted_to = require_string(promoted_to, "payload.promotedToRunId")
            if (
                event_type != "run.updated"
                or payload.get("status") != "cancelled"
                or promoted_to == payload.get("id")
            ):
                raise BridgeDataError("invalid steering promotion")
        provider_value = payload.get("providerInstanceId")
        provider = (
            validate_origin(provider_value, "provider")
            if provider_value is not None
            else None
        )
        return RunEvent(
            thread_id=require_string(payload.get("threadId"), "payload.threadId"),
            run_id=require_string(payload.get("id"), "payload.id"),
            user_message_id=require_string(
                payload.get("userMessageId"), "payload.userMessageId"
            ),
            status=require_string(payload.get("status"), "payload.status"),
            provider=provider,
            promoted_to=promoted_to,
            observed_at=_observed_timestamp(event, payload),
        )

    if event_type == "thread.turn-start-requested":
        return TurnStartEvent(
            thread_id=require_string(payload.get("threadId"), "payload.threadId"),
            message_id=require_string(payload.get("messageId"), "payload.messageId"),
            observed_at=_observed_timestamp(event, payload),
        )

    if event_type == "thread.turn-interrupt-requested":
        turn_value = payload.get("turnId")
        return TurnInterruptEvent(
            thread_id=require_string(payload.get("threadId"), "payload.threadId"),
            turn_id=(
                require_string(turn_value, "payload.turnId")
                if turn_value is not None
                else None
            ),
        )

    if event_type == "thread.session-set":
        thread_id = require_string(payload.get("threadId"), "payload.threadId")
        session_value = payload.get("session")
        if not isinstance(session_value, dict):
            raise BridgeDataError("payload.session must be an object")
        session = cast(JsonObject, session_value)
        status = require_string(session.get("status"), "payload.session.status")
        turn_value = session.get("activeTurnId")
        active_turn_id = (
            require_string(turn_value, "payload.session.activeTurnId")
            if turn_value is not None
            else None
        )
        provider_value = session.get("providerName")
        provider = (
            validate_origin(provider_value, "provider")
            if provider_value is not None
            else None
        )
        return SessionSetEvent(
            thread_id=thread_id,
            status=status,
            active_turn_id=active_turn_id,
            provider=provider,
            observed_at=_observed_timestamp(event, payload),
        )

    if event_type == "thread.message-sent":
        context = payload.get("context")
        if isinstance(context, dict) and context.get("guest") is not None:
            return IgnoredEvent()
        role = payload.get("role")
        if role == "user":
            event_id = require_string(event.get("eventId"), "eventId")
            surface = _record_origin(record, "surface", default_surface)
            provider = _record_origin(record, "provider", default_provider)
            thread_id = require_string(payload.get("threadId"), "payload.threadId")
            message_id = require_string(payload.get("messageId"), "payload.messageId")
            occurred_at = payload.get("createdAt")
            if occurred_at is None:
                occurred_at = event.get("occurredAt")
            normalized_occurred_at = require_timestamp(occurred_at, "occurred_at")
            text = payload.get("text")
            if not isinstance(text, str):
                raise BridgeDataError("user message text must be a string")
            attachment_count, attachment_summaries = _attachment_metadata(
                payload.get("attachments"), payload.get("attachmentCount")
            )
            turn_value = payload.get("turnId")
            turn_id = (
                require_string(turn_value, "payload.turnId")
                if turn_value is not None
                else None
            )
            return UserMessageEvent(
                event_id=event_id,
                activity_event_id=activity_identity(surface, "event", event_id),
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
        if role == "assistant":
            thread_id = require_string(payload.get("threadId"), "payload.threadId")
            turn_value = payload.get("turnId")
            if turn_value is None:
                return IgnoredEvent()
            turn_id = require_string(turn_value, "payload.turnId")
            text = payload.get("text")
            streaming = payload.get("streaming")
            if not isinstance(text, str) or not isinstance(streaming, bool):
                raise BridgeDataError("assistant message fields are malformed")
            return AssistantMessageEvent(
                thread_id=thread_id,
                turn_id=turn_id,
                message_id=require_string(
                    payload.get("messageId"), "payload.messageId"
                ),
                text=text,
                streaming=streaming,
                observed_at=_observed_timestamp(event, payload),
            )

    return IgnoredEvent()


@dataclass
class PendingExchange:
    """In-flight user exchange awaiting turn completion or inactivity expiry."""

    user_event_id: str
    thread_id: str
    user_message_id: str
    source_sequence: int
    occurred_at: str
    surface: str
    provider: str
    user_text: str
    assistant_text: str
    attachment_count: int
    attachment_summaries: list[str]
    turn_requested: bool
    turn_id: str | None
    last_observed_at: dt.datetime

    @property
    def activity_event_id(self) -> str:
        return activity_identity(self.surface, "event", self.user_event_id)

    def deadline(self) -> dt.datetime:
        timeout = (
            BOUND_PENDING_TIMEOUT
            if self.turn_id is not None
            else UNBOUND_PENDING_TIMEOUT
        )
        return self.last_observed_at + timeout

    def observe(self, observed_at: dt.datetime, *, now: dt.datetime) -> None:
        frontier = _wait_frontier(observed_at, now)
        if frontier > self.last_observed_at:
            self.last_observed_at = frontier

    def to_json(self) -> JsonObject:
        return {
            "user_event_id": self.user_event_id,
            "thread_id": self.thread_id,
            "user_message_id": self.user_message_id,
            "source_sequence": self.source_sequence,
            "occurred_at": self.occurred_at,
            "surface": self.surface,
            "provider": self.provider,
            "user_text": self.user_text,
            "assistant_text": self.assistant_text,
            "attachment_count": self.attachment_count,
            "attachment_summaries": list(self.attachment_summaries),
            "turn_requested": self.turn_requested,
            "turn_id": self.turn_id,
            "last_observed_at": self.last_observed_at.isoformat(),
        }

    @classmethod
    def from_json(cls, value: object) -> PendingExchange:
        if not isinstance(value, dict):
            raise BridgeDataError("pending exchange is malformed")
        item = cast(JsonObject, value)
        source_sequence = item.get("source_sequence")
        attachment_count = item.get("attachment_count")
        attachment_summaries = item.get("attachment_summaries")
        user_text = item.get("user_text")
        assistant_text = item.get("assistant_text")
        turn_requested = item.get("turn_requested")
        turn_id_value = item.get("turn_id")
        if (
            not isinstance(source_sequence, int)
            or isinstance(source_sequence, bool)
            or source_sequence < 1
            or not isinstance(attachment_count, int)
            or isinstance(attachment_count, bool)
            or attachment_count < 0
            or not isinstance(attachment_summaries, list)
            or not isinstance(user_text, str)
            or not isinstance(assistant_text, str)
            or not isinstance(turn_requested, bool)
        ):
            raise BridgeDataError("pending exchange is malformed")
        parsed_attachment_summaries: list[str] = []
        for summary in cast(list[object], attachment_summaries):
            if not isinstance(summary, str):
                raise BridgeDataError("pending exchange is malformed")
            parsed_attachment_summaries.append(summary)
        if len(parsed_attachment_summaries) > MAX_ATTACHMENT_SUMMARIES:
            raise BridgeDataError("pending attachment metadata exceeds its bound")
        if attachment_count < len(parsed_attachment_summaries):
            raise BridgeDataError("pending exchange attachment count is malformed")
        return cls(
            user_event_id=require_string(item.get("user_event_id"), "user_event_id"),
            thread_id=require_string(item.get("thread_id"), "thread_id"),
            user_message_id=require_string(
                item.get("user_message_id"), "user_message_id"
            ),
            source_sequence=source_sequence,
            occurred_at=require_timestamp(item.get("occurred_at"), "occurred_at"),
            surface=validate_origin(item.get("surface"), "surface"),
            provider=validate_origin(item.get("provider"), "provider"),
            user_text=user_text,
            assistant_text=assistant_text,
            attachment_count=attachment_count,
            attachment_summaries=parsed_attachment_summaries,
            turn_requested=turn_requested,
            turn_id=(
                require_string(turn_id_value, "turn_id")
                if turn_id_value is not None
                else None
            ),
            last_observed_at=parse_timestamp(
                item.get("last_observed_at"), "last_observed_at"
            ),
        )


def build_capture_payload(pending: PendingExchange, *, now: dt.datetime) -> JsonObject:
    """Build the conservative ``ambiguous`` SecondBrain activity capture request body."""
    attachment_text = "; ".join(pending.attachment_summaries)
    if pending.attachment_count > len(pending.attachment_summaries):
        attachment_text += (
            ("; " if attachment_text else "")
            + f"그 외 {pending.attachment_count - len(pending.attachment_summaries)}개"
        )
    user_excerpt = _safe_excerpt(pending.user_text)
    if not user_excerpt and pending.attachment_count:
        user_excerpt = _safe_excerpt(
            f"첨부 {pending.attachment_count}개: {attachment_text}"
        )
    assistant_excerpt = _safe_excerpt(pending.assistant_text)
    obvious_question = "?" in pending.user_text or "？" in pending.user_text
    headline = _single_line(pending.user_text, limit=150)
    if not headline and pending.attachment_count:
        headline = _single_line(
            f"첨부 {pending.attachment_count}개: {attachment_text}",
            limit=150,
        )
    headline = headline or "내용 없는 사용자 발화"
    action = "물었다" if obvious_question else "말했다"
    response = f" {pending.provider} 제공자가 응답했다." if assistant_excerpt else ""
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
                "summary": f"{pending.provider} 제공자의 응답이다. 검증 전 후보다.",
                "excerpt": assistant_excerpt,
            }
        )

    source_namespace = _portable_fragment(pending.surface)
    return {
        "event_id": pending.activity_event_id,
        "exchange_id": activity_identity(
            pending.surface, "exchange", pending.user_event_id
        ),
        "occurred_at": pending.occurred_at,
        "now": now.astimezone(KST).isoformat(timespec="seconds"),
        "timezone": "Asia/Seoul",
        "surface": pending.surface,
        "provider": pending.provider,
        "source_ref": (
            f"{source_namespace}:thread:{_source_token(pending.thread_id)}"
            f"/message:{_source_token(pending.user_message_id)}"
            f"/event:{_source_token(pending.user_event_id)}"
        ),
        "source_sequence": pending.source_sequence,
        "admission": "ambiguous",
        "exclusion_reason": None,
        "topic": headline,
        "summary": f"사용자가 ‘{headline}’에 관해 {action}.{response}",
        "utterances": utterances,
        "related_owners": [],
        "correction_of": None,
    }


def _ready_capture(value: object, last_sequence: int) -> ReadyCapture:
    """Validate the bridge's restricted evidence schema before a durable replay."""
    if not isinstance(value, dict) or set(value) != {
        "event_id", "exchange_id", "occurred_at", "now", "timezone", "surface",
        "provider", "source_ref", "source_sequence", "admission", "exclusion_reason",
        "topic", "summary", "utterances", "related_owners", "correction_of",
    }:
        raise BridgeDataError("ready capture payload is malformed")
    payload = cast(JsonObject, value)
    sequence = payload["source_sequence"]
    if (
        type(sequence) is not int or not 1 <= sequence <= last_sequence
        or payload["timezone"] != "Asia/Seoul"
        or payload["admission"] != "ambiguous"
        or payload["exclusion_reason"] is not None
        or payload["related_owners"] != []
        or payload["correction_of"] is not None
    ):
        raise BridgeDataError("ready capture violates the bridge admission contract")
    occurred_at = require_timestamp(payload["occurred_at"], "ready.occurred_at")
    _ = parse_timestamp(payload["now"], "ready.now")
    surface = validate_origin(payload["surface"], "surface")
    _ = validate_origin(payload["provider"], "provider")
    namespace = _portable_fragment(surface)
    event_id = require_string(payload["event_id"], "ready.event_id")
    fragment = event_id.removeprefix(f"{namespace}:event:")
    if (
        not PORTABLE_ID.fullmatch(fragment)
        or event_id != activity_identity(surface, "event", fragment)
        or payload["exchange_id"] != activity_identity(surface, "exchange", fragment)
    ):
        raise BridgeDataError("ready capture has an invalid identity")

    def evidence_text(raw: object, limit: int, *, multiline: bool = False) -> str:
        text = require_string(raw, "ready evidence")
        if (
            not text.strip() or len(text) > limit
            or "<!-- secondbrain:" in text.casefold()
            or (not multiline and ("\n" in text or "\r" in text))
        ):
            raise BridgeDataError("ready capture contains unsafe evidence")
        return text

    source = evidence_text(payload["source_ref"], 500)
    token = r"[A-Za-z0-9._:@+~%\-]{1,120}"
    if not re.fullmatch(
        rf"{re.escape(namespace)}:thread:{token}/message:{token}/event:{token}", source
    ):
        raise BridgeDataError("ready capture has an invalid source reference")
    _ = evidence_text(payload["topic"], 150)
    _ = evidence_text(payload["summary"], 1000)
    utterances = payload["utterances"]
    if not isinstance(utterances, list) or not 1 <= len(utterances) <= 2:
        raise BridgeDataError("ready capture requires attributed utterances")
    for index, raw in enumerate(cast(list[object], utterances)):
        if not isinstance(raw, dict) or set(raw) - {"role", "act", "summary", "excerpt"}:
            raise BridgeDataError("invalid ready utterance")
        item = cast(JsonObject, raw)
        if index == 0:
            if item.get("role") != "user" or item.get("act") not in ("question", "utterance"):
                raise BridgeDataError("invalid ready user attribution")
        elif item.get("role") != "assistant" or item.get("act") != "utterance":
            raise BridgeDataError("invalid ready assistant attribution")
        _ = evidence_text(item.get("summary"), 1000)
        if "excerpt" in item or index == 1:
            _ = evidence_text(item.get("excerpt"), MAX_EXCERPT, multiline=True)
    return ReadyCapture(event_id, occurred_at, payload)


def _manifest_entry_from_json(value: object) -> SourceManifestEntry:
    if not isinstance(value, dict):
        raise BridgeDataError("source manifest entry is malformed")
    item = cast(JsonObject, value)
    if set(item) != {"event_id", "occurred_at"}:
        raise BridgeDataError("source manifest entry is malformed")
    return {
        "event_id": require_string(item.get("event_id"), "manifest.event_id"),
        "occurred_at": require_timestamp(
            item.get("occurred_at"), "manifest.occurred_at"
        ),
    }


@dataclass
class BridgeState:
    """Unacknowledged evidence, including repair work, shares one audit bound."""

    last_sequence: int = 0
    pending: dict[str, PendingExchange] = field(default_factory=dict)
    active_turns: dict[str, str] = field(default_factory=dict)
    ready: list[ReadyCapture] = field(default_factory=list)
    retries: dict[str, Retry] = field(default_factory=dict)
    quarantine: list[QuarantinedCapture] = field(default_factory=list)
    capture_generation: int = 0
    audited_generation: int = 0
    pending_run_providers: dict[str, PendingRunHint] = field(default_factory=dict)

    def source_manifest(self) -> dict[str, SourceManifestEntry]:
        manifest: dict[str, SourceManifestEntry] = {}
        for item in self.pending.values():
            event_id = item.activity_event_id
            manifest[event_id] = {
                "event_id": event_id,
                "occurred_at": item.occurred_at,
            }
        for ready_item in [*self.ready, *(item.capture for item in self.quarantine)]:
            manifest[ready_item.event_id] = {
                "event_id": ready_item.event_id,
                "occurred_at": ready_item.occurred_at,
            }
        return manifest

    def sorted_manifest(self) -> list[SourceManifestEntry]:
        return sorted(
            self.source_manifest().values(),
            key=lambda item: (item["occurred_at"], item["event_id"]),
        )

    def active_event_count(self) -> int:
        return len(self.pending) + len(self.ready) + len(self.quarantine)

    def due_captures(self, now: dt.datetime) -> list[ReadyCapture]:
        return [
            item for item in self.ready
            if item.event_id not in self.retries or self.retries[item.event_id].retry_at <= now
        ]

    def ack_ready(self, item: ReadyCapture) -> None:
        self.ready.remove(item)
        self.retries.pop(item.event_id, None)
        self.capture_generation += 1

    def record_failure(
        self, item: ReadyCapture, *, now: dt.datetime, rejection: str | None = None
    ) -> Retry | None:
        """Return the scheduled retry, or move the evidence to manual repair."""
        previous = self.retries.pop(item.event_id, None)
        attempts = 1 if previous is None else previous.attempts + 1
        self.capture_generation += 1
        if rejection is not None or attempts >= MAX_CAPTURE_ATTEMPTS:
            self.ready.remove(item)
            self.quarantine.append(
                QuarantinedCapture(item, attempts, rejection or "RETRIES_EXHAUSTED")
            )
            return None
        # The poll interval is two minutes. Back off for 2, 4, 8, then 16.
        retry = Retry(attempts, now + dt.timedelta(minutes=2**attempts))
        self.retries[item.event_id] = retry
        return retry

    def try_admit_event(
        self,
        event: BridgeEvent,
        *,
        sequence: int,
        manifest_capacity: int,
        now: dt.datetime,
    ) -> bool:
        """Apply one new event atomically with duplicate, capacity, and sequence checks.

        Returns False only when a new UserMessageEvent cannot fit in manifest_capacity.
        """
        if isinstance(event, UserMessageEvent):
            if event.event_id in self.pending or event.activity_event_id in self.source_manifest():
                raise BridgeDataError("duplicate active event identity")
            if self.active_event_count() >= manifest_capacity:
                return False
        self._apply_event(
            event,
            sequence=sequence,
            manifest_capacity=manifest_capacity,
            now=now,
        )
        self.last_sequence = sequence
        return True

    def next_pending_deadline(self) -> dt.datetime | None:
        if not self.pending:
            return None
        return min(item.deadline() for item in self.pending.values())

    def _pending_for_turn(
        self, thread_id: str, turn_id: str
    ) -> list[tuple[str, PendingExchange]]:
        return [
            (event_id, item)
            for event_id, item in self.pending.items()
            if item.thread_id == thread_id and item.turn_id == turn_id
        ]

    def _prune_active_turn(self, thread_id: str, turn_id: str) -> None:
        if self.active_turns.get(thread_id) != turn_id:
            return
        if not self._pending_for_turn(thread_id, turn_id):
            _ = self.active_turns.pop(thread_id, None)

    def _finalize(self, user_event_id: str, *, now: dt.datetime) -> None:
        pending = self.pending.pop(user_event_id, None)
        if pending is None:
            return
        if pending.turn_id is not None:
            self._prune_active_turn(pending.thread_id, pending.turn_id)
        payload = build_capture_payload(pending, now=now)
        self.ready.append(_ready_capture(payload, self.last_sequence))

    def _finalize_thread(self, thread_id: str, *, now: dt.datetime) -> None:
        event_ids = [
            event_id
            for event_id, item in self.pending.items()
            if item.thread_id == thread_id
        ]
        for event_id in event_ids:
            self._finalize(event_id, now=now)
        for key in [
            hint_key
            for hint_key, hint in self.pending_run_providers.items()
            if hint.thread_id == thread_id
        ]:
            _ = self.pending_run_providers.pop(key, None)

    def finalize_expired(self, now: dt.datetime) -> int:
        expired = [
            event_id
            for event_id, pending in self.pending.items()
            if pending.deadline() <= now
        ]
        for event_id in expired:
            self._finalize(event_id, now=now)
        return len(expired)

    def _map_running_turn(
        self,
        *,
        thread_id: str,
        turn_id: str,
        provider: str | None,
        observed_at: dt.datetime,
        now: dt.datetime,
    ) -> None:
        existing = self._pending_for_turn(thread_id, turn_id)
        candidates = existing or [
            (event_id, item)
            for event_id, item in self.pending.items()
            if item.thread_id == thread_id
            and item.turn_requested
            and item.turn_id is None
        ]
        # More than one pre-turn candidate is genuinely ambiguous. Preserve
        # each user event for timeout capture instead of guessing which one an
        # assistant delta belongs to.
        if len(candidates) != 1:
            return
        pending = candidates[0][1]
        pending.turn_id = turn_id
        if provider is not None:
            pending.provider = provider
        pending.observe(observed_at, now=now)
        self.active_turns[thread_id] = turn_id

    def _find_run_provider_hint(
        self, *, thread_id: str, message_id: str, turn_id: str | None
    ) -> PendingRunHint | None:
        if turn_id is not None:
            by_run = self.pending_run_providers.get(f"{thread_id}\0{turn_id}")
            if by_run is not None:
                return by_run
        for hint in self.pending_run_providers.values():
            if hint.thread_id == thread_id and hint.user_message_id == message_id:
                return hint
        return None

    def _apply_event(
        self,
        event: BridgeEvent,
        *,
        sequence: int,
        manifest_capacity: int,
        now: dt.datetime,
    ) -> None:
        match event:
            case IgnoredEvent():
                return
            case ThreadSettledEvent():
                self._finalize_thread(event.thread_id, now=now)
                return
            case UserMessageEvent():
                occurred_dt = parse_timestamp(event.occurred_at, "occurred_at")
                hint = self._find_run_provider_hint(
                    thread_id=event.thread_id,
                    message_id=event.message_id,
                    turn_id=event.turn_id,
                )
                resolved_provider = hint.provider if hint is not None else event.provider
                # V2 may emit run.created before the initial message; queued
                # messages are bound later by run.userMessageId instead.
                resolved_turn_id = (
                    event.turn_id
                    if event.turn_id is not None
                    else (hint.run_id if hint is not None else None)
                )
                self.pending[event.event_id] = PendingExchange(
                    user_event_id=event.event_id,
                    thread_id=event.thread_id,
                    user_message_id=event.message_id,
                    source_sequence=sequence,
                    occurred_at=event.occurred_at,
                    surface=event.surface,
                    provider=resolved_provider,
                    user_text=event.user_text,
                    assistant_text="",
                    attachment_count=event.attachment_count,
                    attachment_summaries=list(event.attachment_summaries),
                    turn_requested=False,
                    turn_id=resolved_turn_id,
                    # Keep occurred_at as source evidence, but start inactivity at
                    # admission so an old backfill page can meet its following page.
                    last_observed_at=_wait_frontier(occurred_dt, now),
                )
                return
            case AssistantMessageEvent():
                matches = self._pending_for_turn(event.thread_id, event.turn_id)
                if len(matches) != 1:
                    return
                current_pending = matches[0][1]
                current_pending.observe(event.observed_at, now=now)
                if event.streaming or event.text:
                    current_pending.assistant_text = (
                        current_pending.assistant_text + event.text
                    )[:MAX_EXCERPT]
                return
            case RunEvent():
                rebound_from: set[str] = set()
                for pending in self.pending.values():
                    if pending.thread_id != event.thread_id:
                        continue
                    if pending.user_message_id == event.user_message_id:
                        if event.promoted_to is not None:
                            if pending.turn_id in (None, event.run_id):
                                pending.turn_id = event.promoted_to
                                target = self.pending_run_providers.get(
                                    f"{event.thread_id}\0{event.promoted_to}"
                                )
                                if target is not None:
                                    pending.provider = target.provider
                                pending.observe(event.observed_at, now=now)
                                rebound_from.add(event.run_id)
                            continue
                        if pending.turn_id is not None and pending.turn_id != event.run_id:
                            rebound_from.add(pending.turn_id)
                        pending.turn_id = event.run_id
                    if pending.turn_id == event.run_id:
                        if event.provider is not None:
                            pending.provider = event.provider
                        pending.observe(event.observed_at, now=now)
                for previous_turn_id in rebound_from:
                    self._prune_active_turn(event.thread_id, previous_turn_id)
                run_key = f"{event.thread_id}\0{event.run_id}"
                if event.status in {
                    "completed",
                    "interrupted",
                    "failed",
                    "cancelled",
                    "rolled_back",
                }:
                    _ = self.pending_run_providers.pop(run_key, None)
                    # Steering can put several human messages in one V2 run.
                    # Preserve every utterance, without guessing which ambiguous
                    # assistant response belongs to which human message.
                    for event_id, _ in self._pending_for_turn(
                        event.thread_id, event.run_id
                    ):
                        self._finalize(event_id, now=now)
                elif event.provider is not None:
                    self.pending_run_providers[run_key] = PendingRunHint(
                        thread_id=event.thread_id,
                        run_id=event.run_id,
                        user_message_id=event.user_message_id,
                        provider=event.provider,
                        observed_sequence=sequence,
                    )
                    while len(self.pending_run_providers) > manifest_capacity:
                        oldest_key = min(
                            self.pending_run_providers,
                            key=lambda key: self.pending_run_providers[key].observed_sequence,
                        )
                        _ = self.pending_run_providers.pop(oldest_key)
                return
            case TurnStartEvent():
                matches = [
                    item
                    for item in self.pending.values()
                    if item.thread_id == event.thread_id
                    and item.user_message_id == event.message_id
                ]
                if len(matches) == 1:
                    matches[0].turn_requested = True
                    matches[0].observe(event.observed_at, now=now)
                return
            case TurnInterruptEvent():
                turn_id = (
                    event.turn_id
                    if event.turn_id is not None
                    else self.active_turns.get(event.thread_id)
                )
                if turn_id is not None:
                    matches = self._pending_for_turn(event.thread_id, turn_id)
                    if len(matches) == 1:
                        self._finalize(matches[0][0], now=now)
                return
            case SessionSetEvent():
                if (
                    event.status in {"starting", "running"}
                    and event.active_turn_id is not None
                ):
                    self._map_running_turn(
                        thread_id=event.thread_id,
                        turn_id=event.active_turn_id,
                        provider=event.provider,
                        observed_at=event.observed_at,
                        now=now,
                    )
                    return
                if event.status in {"ready", "interrupted", "stopped", "error"}:
                    terminal_turn = event.active_turn_id or self.active_turns.get(
                        event.thread_id
                    )
                    if terminal_turn is not None:
                        matches = self._pending_for_turn(event.thread_id, terminal_turn)
                        if len(matches) == 1:
                            if event.provider is not None:
                                matches[0][1].provider = event.provider
                            matches[0][1].observe(event.observed_at, now=now)
                            self._finalize(matches[0][0], now=now)
                    _ = self.active_turns.pop(event.thread_id, None)
                return
            case _:
                assert_never(event)

    def to_json(self) -> JsonObject:
        encoded: JsonObject = {
            "schema": STATE_SCHEMA,
            "last_sequence": self.last_sequence,
            "pending": {
                user_event_id: item.to_json()
                for user_event_id, item in self.pending.items()
            },
            "active_turns": dict(self.active_turns),
            "ready": [item.payload for item in self.ready],
            "retries": {
                key: {"attempts": retry.attempts, "retry_at": retry.retry_at.isoformat()}
                for key, retry in self.retries.items()
            },
            "quarantine": [
                {"payload": item.capture.payload, "attempts": item.attempts, "reason": item.reason}
                for item in self.quarantine
            ],
            "capture_generation": self.capture_generation,
            "audited_generation": self.audited_generation,
            "source_manifest": self.source_manifest(),
        }
        if self.pending_run_providers:
            encoded["pending_run_providers"] = {
                key: hint.to_json()
                for key, hint in self.pending_run_providers.items()
            }
        return encoded

    @classmethod
    def from_json(
        cls, raw: str, *, manifest_capacity: int = MAX_SOURCE_MANIFEST
    ) -> BridgeState:
        try:
            decoded = cast(object, json.loads(raw))
        except (ValueError, RecursionError) as error:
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
        retries_value = value.get("retries", {})
        quarantine_value = value.get("quarantine", [])
        generation = value.get("capture_generation", 0)
        audited = value.get("audited_generation", 0)
        manifest_value = value.get("source_manifest")
        run_providers_value = value.get("pending_run_providers")
        if (
            not isinstance(last_sequence, int)
            or isinstance(last_sequence, bool)
            or last_sequence < 0
            or not isinstance(pending_value, dict)
            or not isinstance(active_turns_value, dict)
            or not isinstance(ready_value, list)
            or not isinstance(retries_value, dict)
            or not isinstance(quarantine_value, list)
            or type(generation) is not int or type(audited) is not int
            or not 0 <= audited <= generation
            or len(pending_value) + len(ready_value) + len(quarantine_value) > manifest_capacity
            or not isinstance(manifest_value, dict)
            or (
                run_providers_value is not None
                and not isinstance(run_providers_value, dict)
            )
        ):
            raise BridgeDataError("malformed bridge state")

        pending: dict[str, PendingExchange] = {}
        pending_activity_ids: set[str] = set()
        for user_event_id, raw_pending in cast(
            dict[object, object], pending_value
        ).items():
            if not isinstance(user_event_id, str):
                raise BridgeDataError("pending exchange key is malformed")
            parsed_pending = PendingExchange.from_json(raw_pending)
            if parsed_pending.source_sequence > last_sequence:
                raise BridgeDataError("pending sequence exceeds bridge cursor")
            if parsed_pending.user_event_id != user_event_id:
                raise BridgeDataError(
                    "pending exchange key does not match its user event"
                )
            if parsed_pending.activity_event_id in pending_activity_ids:
                raise BridgeDataError(
                    "pending queue contains a duplicate event identity"
                )
            pending_activity_ids.add(parsed_pending.activity_event_id)
            pending[user_event_id] = parsed_pending

        active_turns: dict[str, str] = {}
        for thread_id, turn_id in cast(
            dict[object, object], active_turns_value
        ).items():
            active_turns[require_string(thread_id, "active thread id")] = (
                require_string(turn_id, "active turn id")
            )

        ready = [_ready_capture(raw, last_sequence) for raw in cast(list[object], ready_value)]
        ready_ids = {item.event_id for item in ready}
        if len(ready_ids) != len(ready):
            raise BridgeDataError("ready queue contains a duplicate event identity")
        if not pending_activity_ids.isdisjoint(ready_ids):
            raise BridgeDataError(
                "pending and ready queues share an active event identity"
            )

        retries: dict[str, Retry] = {}
        for key, retry in cast(JsonObject, retries_value).items():
            if key not in ready_ids or not isinstance(retry, dict):
                raise BridgeDataError("unknown ready capture retry")
            attempts = retry.get("attempts")
            if type(attempts) is not int or not 1 <= attempts < MAX_CAPTURE_ATTEMPTS:
                raise BridgeDataError("invalid capture attempt count")
            retries[key] = Retry(attempts, parse_timestamp(retry.get("retry_at"), "retry_at"))

        quarantine: list[QuarantinedCapture] = []
        for repair in cast(list[object], quarantine_value):
            if not isinstance(repair, dict):
                raise BridgeDataError("invalid quarantine entry")
            capture = _ready_capture(repair.get("payload"), last_sequence)
            attempts = repair.get("attempts")
            reason = require_string(repair.get("reason"), "quarantine.reason")
            if (
                type(attempts) is not int or not 1 <= attempts <= MAX_CAPTURE_ATTEMPTS
                or (reason not in PERMANENT_CAPTURE_ERRORS and reason != "RETRIES_EXHAUSTED")
                or capture.event_id in ready_ids or capture.event_id in pending_activity_ids
            ):
                raise BridgeDataError("invalid quarantined capture")
            ready_ids.add(capture.event_id)
            quarantine.append(QuarantinedCapture(capture, attempts, reason))

        pending_run_providers: dict[str, PendingRunHint] = {}
        if run_providers_value is not None:
            run_providers_obj = cast(dict[object, object], run_providers_value)
            if len(run_providers_obj) > manifest_capacity:
                raise BridgeDataError("pending run providers exceed capacity")
            for raw_key, raw_hint in run_providers_obj.items():
                if not isinstance(raw_key, str):
                    raise BridgeDataError("pending run provider key is malformed")
                hint = PendingRunHint.from_json(raw_hint, last_sequence)
                expected_key = f"{hint.thread_id}\0{hint.run_id}"
                if raw_key != expected_key:
                    raise BridgeDataError(
                        "pending run provider key does not match its hint"
                    )
                pending_run_providers[raw_key] = hint

        disk_manifest: dict[str, SourceManifestEntry] = {}
        manifest_object = cast(dict[object, object], manifest_value)
        if len(manifest_object) > manifest_capacity:
            raise BridgeDataError("source manifest exceeds the audit boundary")
        for event_id, raw_entry in manifest_object.items():
            if not isinstance(event_id, str):
                raise BridgeDataError("source manifest key is malformed")
            entry = _manifest_entry_from_json(raw_entry)
            if entry["event_id"] != event_id:
                raise BridgeDataError("source manifest key does not match its event")
            disk_manifest[event_id] = entry

        state = cls(
            last_sequence=last_sequence,
            pending=pending,
            active_turns=active_turns,
            ready=ready,
            retries=retries,
            quarantine=quarantine,
            capture_generation=generation,
            audited_generation=audited,
            pending_run_providers=pending_run_providers,
        )
        expected_manifest = state.source_manifest()
        if disk_manifest != expected_manifest:
            raise BridgeDataError("source manifest does not match pending capture work")

        # V2 steering messages may share a run with the initial user message.
        mapped_turns = {
            (item.thread_id, item.turn_id)
            for item in pending.values()
            if item.turn_id is not None
        }
        if not set(active_turns.items()).issubset(mapped_turns):
            raise BridgeDataError("active turn mapping has no pending user exchange")
        return state
