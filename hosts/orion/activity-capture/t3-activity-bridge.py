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
from collections.abc import Callable, Iterator
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import cast, final

_SCRIPT_DIR = str(Path(__file__).resolve().parent)
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from bridge_state import (  # noqa: E402
    KST,
    MAX_SOURCE_MANIFEST,
    PERMANENT_CAPTURE_ERRORS,
    BridgeDataError,
    BridgeError,
    BridgeState,
    CaptureDeferred,
    CaptureRejected,
    InboxRecord,
    JsonObject,
    PendingExchange,
    ReadyCapture,
    SourceManifestEntry,
    decode_inbox_record,
    parse_inbox_event,
    parse_timestamp,
    require_string,
    validate_origin,
)
from private_io import (  # noqa: E402
    MAX_STATE_BYTES,
    PrivateIoError,
    atomic_write_text,
    exclusive_lock,
    inbox_files,
    read_private_text,
    require_private_directory,
    serialize_json,
)

INSPECTION_SCHEMA = "t3.activity-bridge-inspection.v1"
REQUEST_SCHEMA = "secondbrain.request.v1"

__all__ = [
    "ActivityBridge",
    "BatchChanged",
    "BridgeDataError",
    "BridgeError",
    "BridgeState",
    "CaptureDeferred",
    "CaptureRejected",
    "INSPECTION_SCHEMA",
    "InspectionReport",
    "KST",
    "MAX_SOURCE_MANIFEST",
    "PendingExchange",
    "PreflightFailedError",
    "REQUEST_SCHEMA",
    "RunReport",
    "SecondBrainCliCapture",
    "SourceManifestEntry",
    "main",
    "run_bounded_capture",
]


class PreflightFailedError(BridgeError):
    """External preflight command failed with a specific process exit code."""

    def __init__(self, message: str, *, exit_code: int) -> None:
        super().__init__(message)
        self.exit_code = exit_code


class BatchChanged(BridgeError):
    """The current ready payloads differ from those covered by the pre-audit."""


@dataclass(frozen=True)
class RunReport:
    processed_files: int
    captured_exchanges: int
    awaiting_completion: int
    ready_retries: int
    quarantine_count: int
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
    ready_batch: str | None
    post_audit_generation: int | None
    quarantine_count: int
    capture_actionable: bool
    raw_inbox_events: int
    admitted_files: int
    expired_finalized: int
    next_pending_deadline: str | None


Capture = Callable[[JsonObject], object]
Clock = Callable[[], dt.datetime]
AuditFn = Callable[[str, list[SourceManifestEntry]], JsonObject]


def _now() -> dt.datetime:
    return dt.datetime.now(tz=KST)


def _load_inbox_entry(path: Path) -> tuple[int, InboxRecord, str]:
    try:
        raw = read_private_text(
            path,
            "inbox entry",
            unreadable_message="cannot decode inbox entry",
        )
    except FileNotFoundError as error:
        raise BridgeDataError("cannot decode inbox entry") from error
    return decode_inbox_record(raw, entry_name="private event")


def _load_state(path: Path, *, manifest_capacity: int = MAX_SOURCE_MANIFEST) -> BridgeState:
    try:
        raw = read_private_text(
            path,
            "bridge state",
            unreadable_message="cannot decode bridge state",
            max_bytes=MAX_STATE_BYTES,
        )
    except FileNotFoundError:
        return BridgeState()
    return BridgeState.from_json(raw, manifest_capacity=manifest_capacity)


def _atomic_state_write(path: Path, state_value: BridgeState) -> None:
    contents = serialize_json(state_value.to_json())
    if len(contents.encode("utf-8")) > MAX_STATE_BYTES:
        raise BridgeDataError("bridge state exceeds the file size bound")
    atomic_write_text(
        path,
        contents,
        parent_label="bridge state parent",
    )


def _batch_identity(batch: list[ReadyCapture]) -> str | None:
    if not batch:
        return None
    contents = serialize_json([item.payload for item in batch])
    return hashlib.sha256(contents.encode("utf-8")).hexdigest()


@final
class ActivityBridge:
    """One serialized, replay-safe drain of an immutable T3 event inbox."""

    def __init__(
        self,
        *,
        inbox: Path,
        state_path: Path,
        capture: Capture | None = None,
        lock_path: Path | None = None,
        surface: str = "t3",
        provider: str = "codex",
        manifest_capacity: int = MAX_SOURCE_MANIFEST,
        clock: Clock = _now,
    ) -> None:
        if not 1 <= manifest_capacity <= MAX_SOURCE_MANIFEST:
            raise BridgeDataError("manifest capacity outside the audit bound")
        self.inbox = inbox
        self.state_path = state_path
        self.lock_path = lock_path or state_path.with_name(state_path.name + ".lock")
        self.capture = capture
        self.surface = validate_origin(surface, "surface")
        self.provider = validate_origin(provider, "provider")
        self.manifest_capacity = manifest_capacity
        self.clock = clock

    def _now_aware(self) -> dt.datetime:
        now = self.clock()
        if now.tzinfo is None or now.utcoffset() is None:
            raise BridgeDataError(
                "bridge clock must return an offset-aware timestamp"
            )
        return now

    def _retry_ready(
        self, state_value: BridgeState, batch: list[ReadyCapture]
    ) -> int:
        if self.capture is None:
            raise BridgeError("capture client is required for capture operations")
        captured = 0
        for item in batch:
            try:
                result = self.capture(item.payload)
                if result is False:
                    raise CaptureDeferred(
                        "capture callback rejected the payload",
                        captured_count=captured,
                    )
            except BridgeDataError:
                raise
            except CaptureRejected as error:
                _ = state_value.record_failure(item, now=self._now_aware(), rejection=error.code)
            except (OSError, RuntimeError) as error:
                retry = state_value.record_failure(item, now=self._now_aware())
                if retry is not None:
                    _atomic_state_write(self.state_path, state_value)
                    raise CaptureDeferred(
                        str(error) if isinstance(error, CaptureDeferred) else "capture unavailable",
                        captured_count=captured,
                    ) from error
            else:
                state_value.ack_ready(item)
                captured += 1
            _atomic_state_write(self.state_path, state_value)
        return captured

    @contextlib.contextmanager
    def _locked_state(self) -> Iterator[BridgeState]:
        try:
            require_private_directory(self.inbox, "activity inbox", create=True)
            require_private_directory(
                self.state_path.parent,
                "bridge state parent",
                create=True,
            )
            with exclusive_lock(
                self.lock_path,
                label="bridge state lock",
                create_parent=True,
            ):
                yield _load_state(
                    self.state_path, manifest_capacity=self.manifest_capacity
                )
        except PrivateIoError as error:
            raise BridgeDataError(str(error)) from error

    def _prepare_state(self, state_value: BridgeState) -> tuple[int, int, bool]:
        loaded: list[tuple[int, Path, InboxRecord, str]] = []
        for path in inbox_files(self.inbox):
            sequence, record, fingerprint = _load_inbox_entry(path)
            loaded.append((sequence, path, record, fingerprint))
        loaded.sort(key=lambda item: (item[0], item[1].name))

        processed = 0
        more_input = False
        unlink_paths: list[Path] = []
        seen_batch: dict[int, str] = {}
        for sequence, path, record, fingerprint in loaded:
            prior = seen_batch.get(sequence)
            if prior is not None and prior != fingerprint:
                raise BridgeDataError(
                    f"conflicting inbox entries share sequence {sequence}"
                )
            seen_batch[sequence] = fingerprint
            if sequence > state_value.last_sequence:
                event = parse_inbox_event(
                    record,
                    default_surface=self.surface,
                    default_provider=self.provider,
                )
                if not state_value.try_admit_event(
                    event,
                    sequence=sequence,
                    manifest_capacity=self.manifest_capacity,
                    now=self._now_aware(),
                ):
                    more_input = True
                    break
                processed += 1
            unlink_paths.append(path)

        expired = state_value.finalize_expired(self._now_aware())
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
        manifest = state_value.sorted_manifest()
        next_deadline_dt = state_value.next_pending_deadline()
        next_deadline = next_deadline_dt.isoformat() if next_deadline_dt else None
        pending_count = len(state_value.pending)
        ready_count = len(state_value.ready)
        batch = _batch_identity(state_value.due_captures(self._now_aware()))
        outstanding = (
            state_value.capture_generation
            if state_value.audited_generation != state_value.capture_generation
            else None
        )
        return InspectionReport(
            schema=INSPECTION_SCHEMA,
            has_work=bool(raw_inbox_events or pending_count or batch or outstanding),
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
            ready_batch=batch,
            quarantine_count=len(state_value.quarantine),
            post_audit_generation=outstanding,
            capture_actionable=batch is not None,
            raw_inbox_events=raw_inbox_events,
            admitted_files=admitted_files,
            expired_finalized=expired_finalized,
            next_pending_deadline=next_deadline,
        )

    def prepare_once(self) -> InspectionReport:
        with self._locked_state() as state_value:
            admitted, expired, more_input = self._prepare_state(state_value)
            raw_count = len(inbox_files(self.inbox))
            return self._inspection(
                state_value,
                raw_inbox_events=raw_count,
                admitted_files=admitted,
                expired_finalized=expired,
                more_input=more_input,
            )

    def inspect_once(self) -> InspectionReport:
        with self._locked_state() as state_value:
            raw_count = len(inbox_files(self.inbox))
            return self._inspection(state_value, raw_inbox_events=raw_count)

    def complete_post_audit(self, generation: int) -> InspectionReport:
        with self._locked_state() as state_value:
            if generation == state_value.capture_generation and generation > state_value.audited_generation:
                state_value.audited_generation = generation
                _atomic_state_write(self.state_path, state_value)
            return self._inspection(state_value, raw_inbox_events=len(inbox_files(self.inbox)))

    def capture_once(self, *, audited_batch: str | None) -> RunReport:
        with self._locked_state() as state_value:
            batch = state_value.due_captures(self._now_aware())
            if _batch_identity(batch) != audited_batch:
                raise BatchChanged("ready batch changed during audit")
            more_input = bool(inbox_files(self.inbox))
            captured = self._retry_ready(state_value, batch)
            return RunReport(
                processed_files=0,
                captured_exchanges=captured,
                awaiting_completion=len(state_value.pending),
                ready_retries=len(state_value.ready),
                quarantine_count=len(state_value.quarantine),
                source_event_count=state_value.active_event_count(),
                more_input=more_input,
            )

    def drain_once(self) -> RunReport:
        with self._locked_state() as state_value:
            processed, _expired, more_input = self._prepare_state(state_value)
            captured = self._retry_ready(state_value, state_value.due_captures(self._now_aware()))
            return RunReport(
                processed_files=processed,
                captured_exchanges=captured,
                awaiting_completion=len(state_value.pending),
                ready_retries=len(state_value.ready),
                quarantine_count=len(state_value.quarantine),
                source_event_count=state_value.active_event_count(),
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


def _unique_fields(pairs: list[tuple[str, object]]) -> JsonObject:
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate response field")
    return obj


def _validate_capture_result(result: object, arguments: JsonObject) -> None:
    if not isinstance(result, dict):
        raise CaptureDeferred("missing capture acknowledgment")
    receipt = cast(JsonObject, result)
    try:
        _ = parse_timestamp(receipt.get("captured_at"), "captured_at")
        occurred = parse_timestamp(arguments.get("occurred_at"), "occurred_at")
        week = occurred.astimezone(KST).isocalendar()
    except (BridgeDataError, OverflowError) as error:
        raise CaptureDeferred("invalid capture timestamps") from error
    index = receipt.get("weekly_index")
    if (
        receipt.get("status") != "captured"
        or receipt.get("event_id") != arguments["event_id"]
        or receipt.get("admission") != "ambiguous"
        or receipt.get("canonical_applied") is not True
        or type(receipt.get("idempotent_replay")) is not bool
        or receipt.get("weekly_owner") != f"Logs/{week.year}/W{week.week:02d}.md"
        or type(index) is not int or index < 1
        or any(
            not isinstance(digest := receipt.get(key), str)
            or not re.fullmatch(r"sha256:[0-9a-f]{64}", digest)
            for key in ("owner_revision", "payload_digest", "content_digest")
        )
    ):
        raise CaptureDeferred("invalid capture acknowledgment")


@final
class SecondBrainCliCapture:
    """Typed ``activity.capture`` and ``activity.audit`` adapter for SecondBrain."""

    def __init__(
        self,
        *,
        executable: Path,
        vault_root: Path,
        state_root: Path,
        surface: str = "t3",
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
        self.surface = validate_origin(surface, "surface")
        self.clock = clock

    def _invoke(
        self, request: JsonObject
    ) -> JsonObject:
        try:
            process = subprocess.run(
                self.command,
                input=json.dumps(request, ensure_ascii=False, allow_nan=False) + "\n",
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=60,
                check=False,
            )
        except (OSError, UnicodeError, subprocess.TimeoutExpired) as error:
            raise BridgeError("SecondBrain CLI is unavailable") from error
        try:
            decoded = cast(object, json.loads(process.stdout, object_pairs_hook=_unique_fields))
        except (ValueError, RecursionError) as error:
            raise BridgeError("invalid SecondBrain CLI response") from error
        if (
            not isinstance(decoded, dict)
            or decoded.get("schema") != "secondbrain.response.v1"
            or decoded.get("operation") != request["operation"]
            or decoded.get("request_id") != request["request_id"]
            or type(decoded.get("exit_code")) is not int
            or decoded["exit_code"] != process.returncode
            or "result" not in decoded or "error" not in decoded
        ):
            raise BridgeError("uncorrelated SecondBrain CLI response")
        return cast(JsonObject, decoded)

    def __call__(self, arguments: JsonObject) -> JsonObject:
        event_id = require_string(arguments.get("event_id"), "event_id")
        request_id = "t3-bridge:" + hashlib.sha256(event_id.encode("utf-8")).hexdigest()
        request: JsonObject = {
            "schema": REQUEST_SCHEMA,
            "request_id": request_id,
            "operation": "activity.capture",
            "arguments": arguments,
        }
        try:
            response = self._invoke(request)
        except BridgeError as error:
            raise CaptureDeferred(str(error)) from error
        failure = response["error"]
        if response.get("ok") is False and response["result"] is None and isinstance(failure, dict):
            code = failure.get("code")
            if isinstance(code, str) and PERMANENT_CAPTURE_ERRORS.get(code) == response["exit_code"]:
                raise CaptureRejected(code)
        if response["exit_code"] != 0 or response.get("ok") is not True or failure is not None:
            raise CaptureDeferred("capture was not acknowledged")
        _validate_capture_result(response["result"], arguments)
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
                "source": self.surface,
                "source_events": source_events,
                "now": audit_now,
                "timezone": "Asia/Seoul",
            },
        }
        response = self._invoke(request)
        if response["exit_code"] != 0 or response["error"] is not None:
            raise BridgeError("SecondBrain activity.audit failed")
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
        capture_needed = pre_inspection.capture_actionable or pre_inspection.more_input
        if not capture_needed and pre_inspection.post_audit_generation is None:
            return 0, {
                "status": "needs-repair" if pre_inspection.quarantine_count else "prepared",
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(pre_inspection),
            }

        if not preflight_done and preflight_fn is not None:
            preflight_fn()
            preflight_done = True
        deferred_reason: str | None = None
        captured_this = 0
        if capture_needed:
            _ = audit_fn(f"pre-capture-{batch_count}", pre_inspection.source_events)
            try:
                capture_report = bridge.capture_once(audited_batch=pre_inspection.ready_batch)
                captured_this = capture_report.captured_exchanges
            except BatchChanged:
                batch_count += 1
                continue
            except CaptureDeferred as error:
                deferred_reason = str(error)
                captured_total += error.captured_count

        post_inspection = bridge.inspect_once()
        post_audit: JsonObject | None = None
        post_audit_error: str | None = None
        try:
            post_audit = audit_fn(
                f"post-capture-{batch_count}", post_inspection.source_events
            )
            if post_inspection.post_audit_generation is not None:
                post_inspection = bridge.complete_post_audit(post_inspection.post_audit_generation)
        except BridgeError as audit_error:
            if deferred_reason is None:
                raise
            # Capture already deferred transiently; preserve exit 75 and record
            # the audit error instead of turning a transient outage into exit 65.
            post_audit_error = str(audit_error)

        if deferred_reason is not None:
            report: JsonObject = {
                "status": "deferred",
                "reason": deferred_reason,
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(post_inspection),
            }
            if post_audit is not None:
                report["audit"] = post_audit
            if post_audit_error is not None:
                report["audit_error"] = post_audit_error
            return 75, report

        captured_total += captured_this
        batch_count += 1
        if post_inspection.post_audit_generation is not None:
            continue
        if not post_inspection.more_input and not post_inspection.capture_actionable:
            return 0, {
                "status": "needs-repair" if post_inspection.quarantine_count else "captured",
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(post_inspection),
                "audit": post_audit,
            }
        if (
            captured_this == 0 and not post_inspection.capture_actionable
            and post_inspection.source_event_count >= post_inspection.manifest_capacity
        ):
            return 75, {
                "status": "deferred",
                "reason": "manifest capacity full of unacknowledged exchanges",
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(post_inspection),
                "audit": post_audit,
            }

    final_inspection = bridge.inspect_once()
    if (
        final_inspection.more_input or final_inspection.capture_actionable
        or final_inspection.post_audit_generation is not None
    ):
        return 75, {
            "status": "deferred",
            "reason": f"max_batches ({max_batches}) reached with remaining work",
            "batches": batch_count,
            "captured_exchanges": captured_total,
            "inspection": asdict(final_inspection),
        }
    return 0, {
        "status": "needs-repair" if final_inspection.quarantine_count else "captured",
        "batches": batch_count,
        "captured_exchanges": captured_total,
        "inspection": asdict(final_inspection),
    }


@final
class CliNamespace(argparse.Namespace):
    inbox: Path
    state: Path
    lock: Path | None
    secondbrain_cli: Path | None
    vault_root: Path | None
    secondbrain_state_root: Path | None
    surface: str
    provider: str
    manifest_capacity: int
    mode: str
    audit_phase: str | None
    max_batches: int | None
    preflight_cmd: Path | None

    def __init__(self) -> None:
        super().__init__()
        self.inbox = Path()
        self.state = Path()
        self.lock = None
        self.secondbrain_cli = None
        self.vault_root = None
        self.secondbrain_state_root = None
        self.surface = "t3"
        self.provider = "codex"
        self.manifest_capacity = MAX_SOURCE_MANIFEST
        self.mode = "drain"
        self.audit_phase = None
        self.max_batches = None
        self.preflight_cmd = None


LOCAL_ONLY_MODES = frozenset({"has-work", "inspect", "prepare"})


def _parse_args(argv: list[str] | None) -> CliNamespace:
    parser = argparse.ArgumentParser(
        description="reconstruct T3 exchanges and call typed SecondBrain activity capture"
    )
    _ = parser.add_argument("--inbox", required=True, type=Path)
    _ = parser.add_argument("--state", required=True, type=Path)
    _ = parser.add_argument("--lock", type=Path, default=None)
    _ = parser.add_argument("--secondbrain-cli", type=Path, default=None)
    _ = parser.add_argument("--vault-root", type=Path, default=None)
    _ = parser.add_argument("--secondbrain-state-root", type=Path, default=None)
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
    _ = parser.add_argument("--audit-phase", default=None)
    _ = parser.add_argument("--max-batches", type=int, default=None)
    _ = parser.add_argument("--preflight-cmd", type=Path, default=None)
    args = parser.parse_args(argv, namespace=CliNamespace())
    if args.mode not in LOCAL_ONLY_MODES:
        missing = [
            flag
            for flag, value in (
                ("--secondbrain-cli", args.secondbrain_cli),
                ("--vault-root", args.vault_root),
                ("--secondbrain-state-root", args.secondbrain_state_root),
            )
            if value is None
        ]
        if missing:
            parser.error(
                f"--mode {args.mode} requires: {', '.join(missing)}"
            )
    if args.audit_phase is not None and args.mode != "audit":
        parser.error("--audit-phase is only valid with --mode audit")
    if (args.max_batches is not None or args.preflight_cmd is not None) and args.mode != "run-capture":
        parser.error("--max-batches and --preflight-cmd are only valid with --mode run-capture")
    return args


def _run_preflight_cmd(preflight_path: Path) -> None:
    try:
        proc = subprocess.run(
            [str(preflight_path)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=60,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise BridgeError("capture preflight could not run") from error
    if proc.returncode != 0:
        exit_code = 128 + abs(proc.returncode) if proc.returncode < 0 else proc.returncode
        raise PreflightFailedError(
            f"preflight {preflight_path} failed with exit {exit_code}",
            exit_code=exit_code,
        )


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    try:
        capture_client: SecondBrainCliCapture | None = None
        if args.mode not in LOCAL_ONLY_MODES:
            if (
                args.secondbrain_cli is None
                or args.vault_root is None
                or args.secondbrain_state_root is None
            ):
                raise BridgeDataError(
                    f"--mode {args.mode} requires SecondBrain CLI paths"
                )
            capture_client = SecondBrainCliCapture(
                executable=args.secondbrain_cli,
                vault_root=args.vault_root,
                state_root=args.secondbrain_state_root,
                surface=args.surface,
            )
        bridge = ActivityBridge(
            inbox=args.inbox,
            state_path=args.state,
            lock_path=args.lock,
            capture=capture_client,
            surface=args.surface,
            provider=args.provider,
            manifest_capacity=args.manifest_capacity,
        )
        if args.mode == "prepare":
            payload: JsonObject = asdict(bridge.prepare_once())
        elif args.mode == "capture":
            inspection = bridge.inspect_once()
            if capture_client is None:
                raise BridgeDataError("capture client is required")
            _ = capture_client.audit("pre-capture", inspection.source_events)
            payload = asdict(bridge.capture_once(audited_batch=inspection.ready_batch))
        elif args.mode in {"inspect", "has-work"}:
            inspection = bridge.inspect_once()
            if args.mode == "has-work":
                return 0 if inspection.has_work else 1
            payload = asdict(inspection)
        elif args.mode == "audit":
            if capture_client is None:
                raise BridgeDataError("--mode audit requires SecondBrain CLI paths")
            inspection = bridge.inspect_once()
            payload = capture_client.audit(
                args.audit_phase or "inspect", inspection.source_events
            )
        elif args.mode == "run-capture":
            if capture_client is None:
                raise BridgeDataError(
                    "--mode run-capture requires SecondBrain CLI paths"
                )
            preflight_fn: Callable[[], None] | None = (
                (lambda p=args.preflight_cmd: _run_preflight_cmd(p))
                if args.preflight_cmd is not None
                else None
            )
            exit_code, payload = run_bounded_capture(
                bridge,
                audit_fn=capture_client.audit,
                max_batches=args.max_batches if args.max_batches is not None else 4,
                preflight_fn=preflight_fn,
            )
            stream = sys.stdout if exit_code == 0 else sys.stderr
            # The journal receives counters only. Audit responses and the
            # source manifest are private, including on deferred exits.
            inspection_data = cast(JsonObject, payload["inspection"])
            summary = {
                "status": payload["status"],
                "batches": payload["batches"],
                "captured_exchanges": payload["captured_exchanges"],
                "quarantine_count": inspection_data["quarantine_count"],
                "ready_count": inspection_data["ready_count"],
            }
            _ = stream.write(serialize_json(summary))
            return exit_code
        else:
            payload = asdict(bridge.drain_once())
    except PreflightFailedError as error:
        _ = sys.stderr.write(f"t3-activity-bridge: {error}\n")
        return error.exit_code
    except CaptureDeferred as error:
        _ = sys.stderr.write(f"t3-activity-bridge: capture deferred: {error}\n")
        return 75
    except BridgeError as error:
        _ = sys.stderr.write(f"t3-activity-bridge: {error}\n")
        # systemd treats ExecCondition 1..254 as a clean skip; exit 255 in
        # has-work mode so corrupt or unsafe state fails the unit visibly.
        return 255 if args.mode == "has-work" else 65
    except (OSError, ValueError, RecursionError, OverflowError) as error:
        _ = sys.stderr.write(f"t3-activity-bridge: private transport failure ({type(error).__name__})\n")
        return 255 if args.mode == "has-work" else 65
    _ = sys.stdout.write(json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
