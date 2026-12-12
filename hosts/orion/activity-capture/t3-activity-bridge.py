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
import subprocess
import sys
import time
from collections.abc import Callable, Iterator, Mapping
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import cast, final

_SCRIPT_DIR = str(Path(__file__).resolve().parent)
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from bridge_state import (  # noqa: E402
    KST,
    MAX_SOURCE_MANIFEST,
    BridgeDataError,
    BridgeError,
    BridgeState,
    CaptureDeferred,
    InboxRecord,
    JsonObject,
    PendingExchange,
    SourceManifestEntry,
    parse_inbox_event,
    require_string,
    validate_origin,
)
from private_io import (  # noqa: E402
    PrivateIoError,
    atomic_write_text,
    exclusive_lock,
    read_private_text,
    require_private_directory,
    serialize_json,
)

INSPECTION_SCHEMA = "t3.activity-bridge-inspection.v1"
REQUEST_SCHEMA = "secondbrain.request.v1"

__all__ = [
    "ActivityBridge",
    "BridgeDataError",
    "BridgeError",
    "BridgeState",
    "CaptureDeferred",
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


def _now() -> dt.datetime:
    return dt.datetime.now(tz=KST)


def _load_json_file(path: Path) -> InboxRecord:
    try:
        raw = read_private_text(
            path,
            f"inbox entry {path.name}",
            unreadable_message=f"cannot decode inbox entry: {path.name}",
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


def _load_state(path: Path, *, manifest_capacity: int = MAX_SOURCE_MANIFEST) -> BridgeState:
    try:
        raw = read_private_text(
            path,
            "bridge state",
            unreadable_message="cannot decode bridge state",
        )
    except FileNotFoundError:
        return BridgeState()
    return BridgeState.from_json(raw, manifest_capacity=manifest_capacity)


def _atomic_state_write(path: Path, state_value: BridgeState) -> None:
    atomic_write_text(
        path,
        serialize_json(state_value.to_json()),
        parent_label="bridge state parent",
    )


def _event_sequence(event: Mapping[str, object], path: Path) -> int:
    sequence = event.get("sequence")
    if not isinstance(sequence, int) or isinstance(sequence, bool) or sequence < 1:
        raise BridgeDataError(f"event sequence is invalid: {path.name}")
    return sequence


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

    def _retry_ready(self, state_value: BridgeState) -> int:
        captured = 0
        while (payload := state_value.peek_ready()) is not None:
            try:
                result = self.capture(payload)
                if result is False:
                    raise CaptureDeferred("capture callback rejected the payload")
            except (BridgeDataError, CaptureDeferred):
                raise
            except (OSError, RuntimeError) as error:
                raise CaptureDeferred(str(error)) from error
            state_value.ack_ready()
            _atomic_state_write(self.state_path, state_value)
            captured += 1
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
                awaiting_completion=len(state_value.pending),
                ready_retries=len(state_value.ready),
                source_event_count=state_value.active_event_count(),
                more_input=sum(1 for _ in self.inbox.glob("*.json")) > 0,
            )

    def drain_once(self) -> RunReport:
        with self._locked_state() as state_value:
            processed, _expired, more_input = self._prepare_state(state_value)
            captured = self._retry_ready(state_value)
            return RunReport(
                processed_files=processed,
                captured_exchanges=captured,
                awaiting_completion=len(state_value.pending),
                ready_retries=len(state_value.ready),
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
    ) -> tuple[subprocess.CompletedProcess[str], JsonObject | None]:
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
            raise BridgeError("SecondBrain CLI is unavailable") from error
        try:
            decoded = cast(object, json.loads(process.stdout))
        except json.JSONDecodeError:
            return process, None
        return process, cast(JsonObject, decoded) if isinstance(decoded, dict) else None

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
            process, response = self._invoke(request)
        except BridgeError as error:
            raise CaptureDeferred(str(error)) from error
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
                "source": self.surface,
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

        deferred_reason: str | None = None
        captured_this = 0
        try:
            capture_report = bridge.capture_once()
            captured_this = capture_report.captured_exchanges
        except CaptureDeferred as error:
            deferred_reason = str(error)

        post_inspection = bridge.inspect_once()
        post_audit: JsonObject | None = None
        post_audit_error: str | None = None
        try:
            post_audit = audit_fn(
                f"post-capture-{batch_count}", post_inspection.source_events
            )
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
        if not post_inspection.more_input and not post_inspection.capture_actionable:
            return 0, {
                "status": "captured",
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(post_inspection),
                "audit": post_audit,
            }
        if captured_this == 0:
            # A full batch of still-active pending exchanges cannot make room
            # for later input yet. Preserve it for the bounded retry timer.
            return 75, {
                "status": "deferred",
                "reason": "manifest capacity full of active pending exchanges",
                "batches": batch_count,
                "captured_exchanges": captured_total,
                "inspection": asdict(post_inspection),
                "audit": post_audit,
            }

    final_inspection = bridge.inspect_once()
    if final_inspection.more_input or final_inspection.capture_actionable:
        return 75, {
            "status": "deferred",
            "reason": f"max_batches ({max_batches}) reached with remaining work",
            "batches": batch_count,
            "captured_exchanges": captured_total,
            "inspection": asdict(final_inspection),
        }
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


def _unused_capture(_payload: JsonObject) -> object:
    raise AssertionError("local-only mode must not invoke capture")


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    capture_client: SecondBrainCliCapture | None = None
    if args.mode not in LOCAL_ONLY_MODES:
        assert args.secondbrain_cli is not None
        assert args.vault_root is not None
        assert args.secondbrain_state_root is not None
        capture_client = SecondBrainCliCapture(
            executable=args.secondbrain_cli,
            vault_root=args.vault_root,
            state_root=args.secondbrain_state_root,
            surface=args.surface,
        )
    try:
        bridge = ActivityBridge(
            inbox=args.inbox,
            state_path=args.state,
            lock_path=args.lock,
            capture=capture_client if capture_client is not None else _unused_capture,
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
            assert capture_client is not None
            inspection = bridge.inspect_once()
            payload = capture_client.audit(
                args.audit_phase or "inspect", inspection.source_events
            )
        elif args.mode == "run-capture":
            assert capture_client is not None
            preflight_fn: Callable[[], None] | None = None
            if args.preflight_cmd is not None:
                preflight_path = args.preflight_cmd

                def _run_preflight() -> None:
                    proc = subprocess.run([str(preflight_path)], check=False)
                    if proc.returncode != 0:
                        raise PreflightFailedError(
                            f"preflight {preflight_path} failed with exit {proc.returncode}",
                            exit_code=proc.returncode,
                        )

                preflight_fn = _run_preflight
            exit_code, payload = run_bounded_capture(
                bridge,
                audit_fn=capture_client.audit,
                max_batches=args.max_batches if args.max_batches is not None else 4,
                preflight_fn=preflight_fn,
            )
            stream = sys.stdout if exit_code == 0 else sys.stderr
            _ = stream.write(
                json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n"
            )
            return exit_code
        else:
            payload = asdict(bridge.drain_once())
    except PreflightFailedError as error:
        _ = sys.stderr.write(f"t3-activity-bridge: {error}\n")
        return error.exit_code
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
