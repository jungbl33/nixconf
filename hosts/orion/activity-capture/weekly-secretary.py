#!/usr/bin/env python3
"""Run bounded SecondBrain weekly activity synthesis with strict readback."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import tempfile
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import TypedDict, cast
from zoneinfo import ZoneInfo

_SCRIPT_DIR = str(Path(__file__).resolve().parent)
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from private_io import PrivateIoError, require_private_directory  # noqa: E402

KST = ZoneInfo("Asia/Seoul")
REQUEST_SCHEMA = "secondbrain.request.v1"
RESPONSE_SCHEMA = "secondbrain.response.v1"
ATTENTION_LIMIT = 32
SUBPROCESS_TIMEOUT_SECONDS = 60
VALID_STATUSES = {"no-op", "applied", "needs-review"}

JsonObject = dict[str, object]


class OwnerInventory(TypedDict):
    owners: list[str]
    capture_gaps: list[str]
    stale: list[str]
    omitted: int
    truncated: bool


class SecretaryError(RuntimeError):
    """Raised when weekly secretary preconditions or readback verification fail."""

    def __init__(self, message: str, *, exit_code: int = 1) -> None:
        super().__init__(message)
        self.exit_code = exit_code


def _unique_json_object(pairs: list[tuple[str, object]]) -> JsonObject:
    result: JsonObject = {}
    for key, value in pairs:
        if key in result:
            raise SecretaryError(f"Duplicate JSON field {key!r} in CLI response.")
        result[key] = value
    return result


def _require_object(value: object, field: str) -> JsonObject:
    if not isinstance(value, dict):
        raise SecretaryError(f"{field} must be a JSON object.")
    return cast(JsonObject, value)


def _require_owners(value: object, field: str) -> list[str]:
    if not isinstance(value, list) or not all(
        isinstance(item, str) and re.fullmatch(r"Logs/[0-9]{4}/W[0-9]{2}\.md", item)
        for item in value
    ):
        raise SecretaryError(f"{field} must contain weekly owner paths.")
    return cast(list[str], value)


def _require_nonneg_int(value: object, field: str) -> int:
    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
        raise SecretaryError(f"{field} must be a non-negative integer.")
    return value


def _require_bool(value: object, field: str) -> bool:
    if not isinstance(value, bool):
        raise SecretaryError(f"{field} must be a boolean.")
    return value


def owner_for_date(moment: dt.datetime) -> str:
    iso = moment.isocalendar()
    return f"Logs/{iso.year}/W{iso.week:02d}.md"


def build_owner_inventory(
    audit_result: Mapping[str, object],
    *,
    current_owner: str,
    previous_owner: str,
    attention_limit: int = ATTENTION_LIMIT,
) -> OwnerInventory:
    """Bound attention owners, separating capture gaps from synthesis candidates."""
    if attention_limit < 1:
        raise SecretaryError("attention_limit must be positive.")
    raw_attention = _require_owners(
        audit_result.get("attention_owners"), "audit.attention_owners"
    )
    attention = sorted(set(raw_attention))
    selected = set(
        attention[-attention_limit:] if len(attention) > attention_limit else attention
    )
    all_gaps = set(
        _require_owners(
            audit_result.get("capture_gap_owners"), "audit.capture_gap_owners"
        )
    )
    stale = set(
        _require_owners(
            audit_result.get("synthesis_stale_owners"),
            "audit.synthesis_stale_owners",
        )
    )

    pinned_owners = {previous_owner, current_owner}
    capture_gaps = sorted((all_gaps & selected) | (all_gaps & pinned_owners))
    owners = sorted(((stale & selected) | pinned_owners) - all_gaps)

    attention_count = _require_nonneg_int(
        audit_result.get("attention_owner_count"), "audit.attention_owner_count"
    )
    omitted = max(attention_count - len(selected), 0)
    truncated = _require_bool(
        audit_result.get("attention_owners_truncated"),
        "audit.attention_owners_truncated",
    ) or omitted > 0 or len(attention) > attention_limit
    return {
        "owners": owners,
        "capture_gaps": capture_gaps,
        "stale": sorted(stale & (selected | pinned_owners)),
        "omitted": omitted,
        "truncated": truncated,
    }


def build_no_dirty_summary(
    *,
    review_owners: Sequence[str],
    omitted: int,
    truncated: bool,
    limit: int = ATTENTION_LIMIT,
) -> JsonObject:
    """Build deterministic output when no bounded weekly ledger needs synthesis."""
    if not review_owners and not truncated:
        return {
            "status": "no-op",
            "processed_owners": [],
            "summary": "No bounded weekly ledger has unsynthesized activity evidence.",
        }

    joined = ", ".join(review_owners)
    if review_owners and omitted > 0:
        summary = (
            f"Weekly diagnostics require review for {joined}; the {limit}-owner "
            f"attention bound also omitted {omitted} older attention owner(s)."
        )
    elif review_owners and truncated:
        summary = (
            f"Weekly diagnostics require review for {joined}; upstream activity "
            "audit truncated attention owners."
        )
    elif review_owners:
        summary = f"Weekly diagnostics require review for {joined}."
    elif omitted > 0:
        summary = (
            f"The weekly scan is clean, but the {limit}-owner attention bound "
            f"omitted {omitted} older attention owner(s)."
        )
    else:
        summary = (
            "The weekly scan is clean, but upstream activity audit truncated "
            "attention owners."
        )
    return {
        "status": "needs-review",
        "processed_owners": [],
        "summary": summary,
    }


def render_prompt(
    template: str,
    *,
    now: str,
    dirty_owners: Sequence[str],
    review_owners: Sequence[str],
    attention_truncated: bool,
    omitted_attention_count: int,
) -> str:
    replacements = {
        "@@NOW@@": now,
        "@@OWNERS_JSON@@": json.dumps(list(dirty_owners), ensure_ascii=False),
        "@@REVIEW_OWNERS_JSON@@": json.dumps(list(review_owners), ensure_ascii=False),
        "@@ATTENTION_TRUNCATED@@": "true" if attention_truncated else "false",
        "@@OMITTED_ATTENTION_COUNT@@": str(omitted_attention_count),
    }
    pattern = re.compile("|".join(re.escape(token) for token in replacements))
    return pattern.sub(lambda match: replacements[match.group(0)], template)


def validate_secretary_output(
    result: object,
    *,
    dirty_owners: Sequence[str],
    review_owners: Sequence[str],
    attention_truncated: bool,
) -> tuple[str, list[str]]:
    """Validate structured Codex output against the bounded synthesis contract."""
    if not isinstance(result, dict):
        raise SecretaryError("Secretary output must be a JSON object.")
    obj = cast(JsonObject, result)
    status = obj.get("status")
    processed_raw = obj.get("processed_owners")
    summary = obj.get("summary")
    if (
        not isinstance(status, str)
        or status not in VALID_STATUSES
        or not isinstance(processed_raw, list)
        or not all(isinstance(item, str) for item in processed_raw)
        or not isinstance(summary, str)
        or not summary
    ):
        raise SecretaryError("Secretary output violated the required schema.")
    processed = cast(list[str], processed_raw)
    if len(set(processed)) != len(processed):
        raise SecretaryError("Secretary output contains duplicate processed_owners.")
    if status == "no-op" and processed:
        raise SecretaryError("Secretary status 'no-op' must not list processed_owners.")
    dirty_set = set(dirty_owners)
    unexpected = [owner for owner in processed if owner not in dirty_set]
    if unexpected:
        raise SecretaryError("Secretary processed owners outside bounded candidates.")
    if (review_owners or attention_truncated) and status != "needs-review":
        raise SecretaryError(
            "Secretary must report needs-review for a bounded review condition."
        )
    if status == "applied" and sorted(processed) != sorted(dirty_owners):
        raise SecretaryError(
            "Secretary reported 'applied' without covering every dirty owner."
        )
    return status, processed


class _ActivitySummary:
    __slots__ = ("exists", "dirty", "event_count", "diagnostics")

    def __init__(
        self,
        *,
        exists: bool,
        dirty: bool,
        event_count: int,
        diagnostics: list[object],
    ) -> None:
        self.exists = exists
        self.dirty = dirty
        self.event_count = event_count
        self.diagnostics = diagnostics


def _parse_activity_get_result(
    rc: int,
    response: JsonObject,
    *,
    owner: str,
    purpose: str,
    allow_diagnostics_exit: bool,
) -> _ActivitySummary:
    if response.get("ok") is not True:
        raise SecretaryError(
            f"activity.get ({purpose}, {owner}) returned ok!=true (exit {rc}).",
            exit_code=rc if rc != 0 else 1,
        )
    result = response.get("result")
    if not isinstance(result, dict):
        raise SecretaryError(
            f"activity.get ({purpose}, {owner}) returned non-object result.",
            exit_code=rc if rc != 0 else 1,
        )
    result_obj = cast(JsonObject, result)
    diagnostics = result_obj.get("diagnostics")
    if not isinstance(diagnostics, list):
        raise SecretaryError(
            f"activity.get ({purpose}, {owner}) returned non-list diagnostics.",
            exit_code=rc if rc != 0 else 1,
        )
    if rc != 0:
        if not (
            allow_diagnostics_exit
            and rc == 6
            and response.get("exit_code") == 6
            and len(diagnostics) > 0
        ):
            raise SecretaryError(
                f"activity.get ({purpose}, {owner}) failed with exit {rc}.",
                exit_code=rc,
            )
    exists = result_obj.get("exists")
    dirty = result_obj.get("dirty")
    event_count = result_obj.get("event_count")
    if (
        not isinstance(exists, bool)
        or not isinstance(dirty, bool)
        or not isinstance(event_count, int)
        or isinstance(event_count, bool)
        or event_count < 0
    ):
        raise SecretaryError(
            f"activity.get ({purpose}, {owner}) returned malformed activity fields.",
            exit_code=rc if rc != 0 else 1,
        )
    return _ActivitySummary(
        exists=exists,
        dirty=dirty,
        event_count=event_count,
        diagnostics=diagnostics,
    )


def verify_clean_owners(
    get_activity: Callable[[str, str], tuple[int, JsonObject]],
    owners: Sequence[str],
    *,
    purpose: str,
) -> None:
    """Confirm via typed readback that every listed owner exists, is clean, and has no diagnostics."""
    for owner in owners:
        rc, response = get_activity(owner, purpose)
        summary = _parse_activity_get_result(
            rc,
            response,
            owner=owner,
            purpose=purpose,
            allow_diagnostics_exit=False,
        )
        if not summary.exists or summary.dirty or len(summary.diagnostics) != 0:
            raise SecretaryError(
                f"Typed readback ({purpose}) did not confirm clean ledger for {owner}."
            )


def _call_bridge_audit(bridge_cli: Path, phase: str) -> JsonObject:
    try:
        proc = subprocess.run(
            [str(bridge_cli), "--mode", "audit", "--audit-phase", phase],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=SUBPROCESS_TIMEOUT_SECONDS,
            check=False,
        )
    except (OSError, UnicodeError, subprocess.TimeoutExpired) as error:
        raise SecretaryError(f"activity audit ({phase}) could not run.") from error
    if proc.returncode != 0:
        raise SecretaryError(
            f"activity audit ({phase}) failed with exit {proc.returncode}"
        )
    try:
        decoded = cast(object, json.loads(proc.stdout))
    except (ValueError, RecursionError) as error:
        raise SecretaryError(f"activity audit ({phase}) returned invalid JSON") from error
    if not isinstance(decoded, dict):
        raise SecretaryError(f"activity audit ({phase}) returned non-object JSON")
    return cast(JsonObject, decoded)


def _call_get_activity(
    *,
    secondbrain_cli: Path,
    vault_root: Path,
    state_root: Path,
    owner: str,
    purpose: str,
    now: str,
) -> tuple[int, JsonObject]:
    request = {
        "schema": REQUEST_SCHEMA,
        "request_id": f"secretary-{purpose}-{owner.replace('/', '_')}",
        "operation": "activity.get",
        "arguments": {
            "owner": owner,
            "now": now,
            "timezone": "Asia/Seoul",
            "max_events": 200,
            "max_chars": 64000,
        },
    }
    try:
        proc = subprocess.run(
            [
                str(secondbrain_cli),
                "call",
                "--vault-root",
                str(vault_root),
                "--state-root",
                str(state_root),
            ],
            input=json.dumps(request, ensure_ascii=False, allow_nan=False) + "\n",
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=SUBPROCESS_TIMEOUT_SECONDS,
            check=False,
        )
    except (OSError, UnicodeError, subprocess.TimeoutExpired) as error:
        raise SecretaryError(
            f"activity.get ({purpose}, {owner}) could not run."
        ) from error
    try:
        decoded = cast(
            object, json.loads(proc.stdout, object_pairs_hook=_unique_json_object)
        )
    except SecretaryError:
        raise
    except (ValueError, RecursionError) as error:
        raise SecretaryError(
            f"activity.get ({purpose}, {owner}) returned invalid JSON"
        ) from error
    if not isinstance(decoded, dict):
        raise SecretaryError(f"activity.get ({purpose}, {owner}) returned non-object JSON")
    response = cast(JsonObject, decoded)
    exit_code = response.get("exit_code")
    if (
        response.get("schema") != RESPONSE_SCHEMA
        or response.get("operation") != "activity.get"
        or response.get("request_id") != request["request_id"]
        or not isinstance(exit_code, int)
        or isinstance(exit_code, bool)
        or exit_code != proc.returncode
        or "result" not in response
        or "error" not in response
        or (response.get("ok") is True and response["error"] is not None)
    ):
        raise SecretaryError(
            f"activity.get ({purpose}, {owner}) returned miscorrelated or malformed response envelope",
            exit_code=proc.returncode if proc.returncode != 0 else 1,
        )
    return proc.returncode, response


def run_secretary(
    *,
    audit_fn: Callable[[str], JsonObject],
    get_activity_fn: Callable[[str, str], tuple[int, JsonObject]],
    invoke_codex_fn: Callable[[str, Path], None],
    prompt_template: str,
    now_dt: dt.datetime,
    runtime_parent: Path,
) -> JsonObject:
    """Execute one bounded weekly secretary synthesis pass."""
    if now_dt.tzinfo is None or now_dt.utcoffset() is None:
        raise SecretaryError("now_dt must be an offset-aware datetime.")
    now_kst = now_dt.astimezone(KST)
    now = now_kst.isoformat(timespec="seconds")
    current_owner = owner_for_date(now_kst)
    previous_owner = owner_for_date(now_kst - dt.timedelta(days=7))

    def audit_inventory(phase: str) -> OwnerInventory:
        response = _require_object(audit_fn(phase), "activity audit")
        result = _require_object(response.get("result"), "activity audit.result")
        if (
            response.get("ok") is not True or response.get("operation") != "activity.audit"
            or result.get("status") != "audited"
        ):
            raise SecretaryError(f"Invalid {phase} audit.")
        return build_owner_inventory(
            result, current_owner=current_owner, previous_owner=previous_owner
        )

    def reconcile(outcome: JsonObject) -> JsonObject:
        post = audit_inventory("post-synthesis")
        findings = []
        if post["capture_gaps"]:
            findings.append("Capture gaps in " + ", ".join(post["capture_gaps"]))
        if post["stale"]:
            findings.append("Stale synthesis in " + ", ".join(post["stale"]))
        if post["truncated"]:
            findings.append(f"Attention truncated ({post['omitted']} known omissions)")
        if findings:
            summary = "" if outcome["status"] == "no-op" else f"{outcome['summary']} "
            return {**outcome, "status": "needs-review",
                    "summary": summary + ". ".join(findings) + "."}
        return outcome

    inventory = audit_inventory("pre-synthesis")
    candidate_owners = inventory["owners"]
    review_owners = list(inventory["capture_gaps"])
    attention_truncated = inventory["truncated"]
    omitted_attention_count = inventory["omitted"]

    dirty_owners: list[str] = []
    for owner in candidate_owners:
        rc, response = get_activity_fn(owner, "preflight")
        summary = _parse_activity_get_result(
            rc,
            response,
            owner=owner,
            purpose="preflight",
            allow_diagnostics_exit=True,
        )
        if summary.diagnostics:
            review_owners.append(owner)
        elif summary.exists and summary.dirty and summary.event_count > 0:
            dirty_owners.append(owner)

    if not dirty_owners:
        outcome = build_no_dirty_summary(
            review_owners=review_owners,
            omitted=omitted_attention_count,
            truncated=attention_truncated,
        )
        return reconcile(outcome)

    prompt = render_prompt(
        prompt_template,
        now=now,
        dirty_owners=dirty_owners,
        review_owners=review_owners,
        attention_truncated=attention_truncated,
        omitted_attention_count=omitted_attention_count,
    )

    runtime_dir = runtime_parent / "secondbrain-weekly-secretary"
    try:
        require_private_directory(runtime_dir, "weekly secretary runtime", create=True)
    except PrivateIoError as error:
        raise SecretaryError(str(error)) from error
    fd, tmp_name = tempfile.mkstemp(
        dir=runtime_dir, prefix="result.", suffix=".json"
    )
    os.close(fd)
    output_path = Path(tmp_name)
    try:
        invoke_codex_fn(prompt, output_path)
        try:
            decoded = cast(object, json.loads(output_path.read_text(encoding="utf-8")))
        except (OSError, ValueError, RecursionError) as error:
            raise SecretaryError("failed to read Codex output") from error
    finally:
        output_path.unlink(missing_ok=True)

    output_status, processed_owners = validate_secretary_output(
        decoded,
        dirty_owners=dirty_owners,
        review_owners=review_owners,
        attention_truncated=attention_truncated,
    )
    verify_clean_owners(get_activity_fn, processed_owners, purpose="readback")
    if output_status == "no-op":
        verify_clean_owners(get_activity_fn, dirty_owners, purpose="noop-readback")

    return reconcile(cast(JsonObject, decoded))


def _parse_args(argv: list[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument("--bridge-cli", required=True, type=Path)
    _ = parser.add_argument("--secondbrain-cli", required=True, type=Path)
    _ = parser.add_argument("--vault-root", required=True, type=Path)
    _ = parser.add_argument("--secondbrain-state-root", required=True, type=Path)
    _ = parser.add_argument("--prompt-file", required=True, type=Path)
    _ = parser.add_argument("--codex-bin", required=True, type=Path)
    _ = parser.add_argument("--codex-profile", required=True)
    _ = parser.add_argument("--workspace", required=True, type=Path)
    _ = parser.add_argument("--output-schema", required=True, type=Path)
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    if not (args.secondbrain_cli.is_file() and os.access(args.secondbrain_cli, os.X_OK)):
        print(f"secondbrain executable missing: {args.secondbrain_cli}", file=sys.stderr)
        return 1
    if not args.prompt_file.is_file() or args.prompt_file.is_symlink():
        print(f"secretary prompt must be a regular file: {args.prompt_file}", file=sys.stderr)
        return 1
    codex_home_env = os.environ.get("CODEX_HOME")
    if not codex_home_env:
        print("CODEX_HOME is required", file=sys.stderr)
        return 1
    # Codex silently ignores a missing `-p` profile file and falls back to base
    # `config.toml`; verify the synthesizer profile exists before running.
    profile_path = Path(codex_home_env) / f"{args.codex_profile}.config.toml"
    if not profile_path.is_file():
        print(f"codex profile missing: {profile_path}", file=sys.stderr)
        return 1
    runtime_dir_env = os.environ.get("XDG_RUNTIME_DIR")
    if not runtime_dir_env:
        print("XDG_RUNTIME_DIR is required", file=sys.stderr)
        return 1

    now_dt = dt.datetime.now(tz=KST)
    now_iso = now_dt.isoformat(timespec="seconds")

    def invoke_codex(prompt: str, output_path: Path) -> None:
        cmd = [
            str(args.codex_bin),
            "--strict-config",
            "-p",
            args.codex_profile,
            "exec",
            "--ephemeral",
            "-C",
            str(args.workspace),
            "-s",
            "read-only",
            "--output-schema",
            str(args.output_schema),
            "--output-last-message",
            str(output_path),
            prompt,
        ]
        subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)

    try:
        result = run_secretary(
            audit_fn=lambda phase: _call_bridge_audit(args.bridge_cli, phase),
            get_activity_fn=lambda owner, purpose: _call_get_activity(
                secondbrain_cli=args.secondbrain_cli,
                vault_root=args.vault_root,
                state_root=args.secondbrain_state_root,
                owner=owner,
                purpose=purpose,
                now=now_iso,
            ),
            invoke_codex_fn=invoke_codex,
            prompt_template=args.prompt_file.read_text(encoding="utf-8"),
            now_dt=now_dt,
            runtime_parent=Path(runtime_dir_env),
        )
    except SecretaryError as error:
        print(f"secondbrain-weekly-secretary: {error}", file=sys.stderr)
        return error.exit_code
    except (
        subprocess.CalledProcessError,
        OSError,
        ValueError,
        RecursionError,
    ) as error:
        print(f"secondbrain-weekly-secretary: execution failed ({type(error).__name__})", file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
