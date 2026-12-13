#!/usr/bin/env bash
set -euo pipefail

patch_t3_wrapper() {
  local src="$1"
  local stubs="$2"
  local out="$3"
  "$PYTHON3_EXE" - "$src" "$stubs" "$out" <<'PY'
import os
import re
import shlex
import sys
from pathlib import Path

src, stubs, out = sys.argv[1:]
text = Path(src).read_text(encoding="utf-8")
matches = re.findall(r"^(?:export )?T3_BIN=(.+)$", text, flags=re.M)
assert len(matches) == 1, f"expected 1 T3_BIN assignment in {src}, found {matches!r}"
orig_tokens = shlex.split(matches[0])
assert len(orig_tokens) == 1, f"unexpected T3_BIN expression in {src}: {matches[0]!r}"
orig_bin = orig_tokens[0]
assert os.path.isabs(orig_bin) and os.path.isfile(orig_bin) and os.access(orig_bin, os.X_OK), (
    f"packaged T3_BIN is not an executable file: {orig_bin!r}"
)
text, bin_count = re.subn(
    r"^(?:export )?T3_BIN=.*$",
    f"export T3_BIN={shlex.quote(f'{stubs}/t3')}",
    text,
    flags=re.M,
)
assert bin_count == 1, f"expected 1 T3_BIN assignment in {src}, replaced {bin_count}"
assert 'export PATH="' in text, f"missing export PATH prefix in {src}"
text = text.replace('export PATH="', f'export PATH="{stubs}:', 1)
Path(out).write_text(text, encoding="utf-8")
os.chmod(out, 0o700)
PY
}

prepare_t3_link_harness() {
  local work="$1"
  local exe="$2"
  local port="$3"
  local expected_base_dir="$4"
  mkdir -p "$work/stubs"
  printf '#!%s\nprintf "active\\n"\n' "$RUNTIME_SHELL" >"$work/stubs/systemctl"
  printf '#!%s\nprintf "LISTEN 0 128 127.0.0.1:%s 0.0.0.0:*\\n"\n' \
    "$RUNTIME_SHELL" "$port" >"$work/stubs/ss"
  printf '#!%s\n' "$RUNTIME_SHELL" >"$work/stubs/ssh"
  cat >>"$work/stubs/ssh" <<'SH'
printf '%s\n' "SSH_STDERR_SENTINEL" >&2
if [ -n "${T3_STUB_SSH_OUT:-}" ]; then
  printf '%s\n' "$T3_STUB_SSH_OUT"
fi
exit "${T3_STUB_SSH_RC:-1}"
SH
  printf '#!%s\necho "${T3_STUB_UID:-1000}"\n' "$RUNTIME_SHELL" >"$work/stubs/id"
  printf '#!%s\nEXPECTED_BASE_DIR=%q\n' "$RUNTIME_SHELL" "$expected_base_dir" >"$work/stubs/t3"
  cat >>"$work/stubs/t3" <<'SH'
if [ -n "${T3_STUB_CALLED_LOG:-}" ]; then
  printf '%s\n' "$*" >>"$T3_STUB_CALLED_LOG"
fi
has_base_dir_and_json() {
  local found_dir=0 found_json=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --base-dir)
        shift
        [ "${1:-}" = "$EXPECTED_BASE_DIR" ] && found_dir=1
        ;;
      --json) found_json=1 ;;
    esac
    shift || true
  done
  [ "$found_dir" -eq 1 ] && [ "$found_json" -eq 1 ]
}
if [ "$#" -ge 4 ] && [ "$3" = "environment" ] && [ "$4" = "list" ]; then
  if ! has_base_dir_and_json "$@"; then
    echo "environment list missing expected --base-dir $EXPECTED_BASE_DIR and --json: $*" >&2
    exit 98
  fi
  if [ "${T3_STUB_ENV_RC:-0}" -ne 0 ]; then
    echo "stub environment list error" >&2
    exit "$T3_STUB_ENV_RC"
  fi
  exec cat "$T3_STUB_ENV_JSON"
fi
if [ "$#" -ge 5 ] && [ "$3" = "environment" ] && [ "$4" = "unlink" ]; then
  if [ -n "${T3_STUB_UNLINK_LOG:-}" ]; then
    printf '%s\n' "$*" >>"$T3_STUB_UNLINK_LOG"
  fi
  exit 0
fi
if [ "$#" -ge 5 ] && [ "$3" = "environment" ] && [ "$4" = "link" ]; then
  if [ -n "${T3_STUB_LINK_LOG:-}" ]; then
    printf '%s\n' "$*" >>"$T3_STUB_LINK_LOG"
  fi
  if [ "${T3_STUB_REJECT_CODE:-0}" = 1 ]; then
    echo "Rejected $*" >&2
    exit 1
  fi
  if [ -n "${T3_STUB_ENV_AFTER_LINK_JSON:-}" ] && [ -n "${T3_STUB_ENV_JSON:-}" ]; then
    cp "$T3_STUB_ENV_AFTER_LINK_JSON" "$T3_STUB_ENV_JSON"
  fi
  exit 0
fi
if [ "$#" -ge 5 ] && [ "$3" = "auth" ] && [ "$4" = "pairing" ] && [ "$5" = "create" ]; then
  if [ -n "${T3_STUB_CODE_LOG:-}" ]; then
    printf '%s\n' "$*" >>"$T3_STUB_CODE_LOG"
  fi
  printf '{"credential":"pair_stub_tok"}\n'
  exit 0
fi
echo "unexpected t3-link stub call: $*" >&2
exit 99
SH
  chmod +x "$work/stubs/id" "$work/stubs/systemctl" "$work/stubs/ss" "$work/stubs/ssh" "$work/stubs/t3"
  patch_t3_wrapper "$exe" "$work/stubs" "$work/t3-link"
}

run_t3_link_tests() {
  # Behavioral check of host-setup-t3-link (full on Torvalds).
  (
    local exe="$TORVALDS_T3_LINK_EXE"
    local work="$PWD/t3-link-torvalds"
    local bad_args="" empty_flag="" rc=0 code_line=""
    for bad_args in "--bogus" "--strict" "--access invalid" "--ttl 5m" "--label foo" "--ttl 5m --status" "--force --status" "--access full-access --code" "bogushost"; do
      # shellcheck disable=SC2086
      if "$exe" $bad_args >/dev/null 2>&1; then
        echo "torvalds: host-setup-t3-link accepted $bad_args" >&2
        exit 1
      else
        rc=$?
        test "$rc" -eq 2
      fi
    done
    for empty_flag in --ttl --label --access --from --unlink; do
      if "$exe" "$empty_flag" "" >/dev/null 2>&1; then
        echo "torvalds: host-setup-t3-link accepted empty $empty_flag" >&2
        exit 1
      else
        rc=$?
        test "$rc" -eq 2
      fi
    done

    prepare_t3_link_harness "$work" "$exe" 3773 "/home/jungblee/.t3"

    if "$work/t3-link" orion PASTED_SECRET >"$work/unrecognized.log" 2>&1; then
      echo "accepted a pairing token as a positional peer" >&2
      exit 1
    fi
    if "$GREP_EXE" -q PASTED_SECRET "$work/unrecognized.log"; then exit 1; fi

    printf '%s\n' '[{"environmentId":"env_orion","label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"environmentId":"env_neumann","label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"environmentId":"env_turing","label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' >"$work/all-reachable.json"
    if root_status_out="$(T3_STUB_UID=0 T3_STUB_CALLED_LOG="$work/root-link-status.log" T3_STUB_ENV_JSON="$work/all-reachable.json" "$work/t3-link" --status 2>&1)"; then
      echo "torvalds: host-setup-t3-link --status succeeded as root" >&2
      exit 1
    fi
    "$GREP_EXE" -Fq -- "without sudo" <<<"$root_status_out"
    test ! -e "$work/root-link-status.log"
    T3_STUB_ENV_JSON="$work/all-reachable.json" "$work/t3-link" --status --strict >/dev/null

    "$JQ_EXE" '.[0].status = "unreachable"' "$work/all-reachable.json" >"$work/one-offline.json"
    T3_STUB_ENV_JSON="$work/one-offline.json" "$work/t3-link" --status >/dev/null
    if T3_STUB_ENV_JSON="$work/one-offline.json" "$work/t3-link" --status --strict >/dev/null 2>&1; then
      echo "torvalds: --status --strict succeeded with unreachable peer" >&2
      exit 1
    fi

    # Unrecognized peer status must fail closed in --status, and setup without --force must re-link it.
    "$JQ_EXE" '.[0].status = "revoked" | .[0].environmentId = "env_revoked"' "$work/all-reachable.json" >"$work/one-revoked.json"
    if T3_STUB_ENV_JSON="$work/one-revoked.json" "$work/t3-link" --status >/dev/null 2>&1; then
      echo "torvalds: --status succeeded with unrecognized peer status" >&2
      exit 1
    fi
    cp "$work/one-revoked.json" "$work/revoked-relink-state.json"
    T3_STUB_ENV_JSON="$work/revoked-relink-state.json" \
      T3_STUB_ENV_AFTER_LINK_JSON="$work/all-reachable.json" \
      T3_STUB_SSH_RC=0 \
      T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com relink_revoked_tok" \
      T3_STUB_UNLINK_LOG="$work/revoked-unlink.log" \
      T3_STUB_LINK_LOG="$work/revoked-link.log" \
      "$work/t3-link" orion >/dev/null
    test ! -s "$work/revoked-unlink.log"
    "$GREP_EXE" -Fq -- "relink_revoked_tok" "$work/revoked-link.log"

    # Empty status/expiresAt fields on one peer (with all other peers healthy) must preserve alignment and fail closed.
    "$JQ_EXE" '.[0].status = "" | .[0].expiresAt = ""' "$work/all-reachable.json" >"$work/empty-status.json"
    if empty_status_out="$(T3_STUB_ENV_JSON="$work/empty-status.json" "$work/t3-link" --status 2>&1)"; then
      echo "torvalds: --status succeeded with empty peer status" >&2
      exit 1
    fi
    "$GREP_EXE" -Fq -- '[INVALID (unknown)] access=full-access expires=-' <<<"$empty_status_out"

    # Requesting narrower --access against an existing broader link must fail with --force guidance,
    # and --force --access must verify the resulting access level after re-linking.
    if access_mismatch_out="$(T3_STUB_ENV_JSON="$work/all-reachable.json" \
      T3_STUB_UNLINK_LOG="$work/access-mismatch-unlink.log" \
      T3_STUB_LINK_LOG="$work/access-mismatch-link.log" \
      "$work/t3-link" --access read-only orion 2>&1)"; then
      echo "torvalds: --access read-only succeeded against existing full-access link" >&2
      exit 1
    fi
    test ! -s "$work/access-mismatch-unlink.log"
    test ! -s "$work/access-mismatch-link.log"
    "$GREP_EXE" -Fq -- "--force" <<<"$access_mismatch_out"

    cp "$work/all-reachable.json" "$work/access-downgrade-state.json"
    if unchanged_access_out="$(T3_STUB_ENV_JSON="$work/access-downgrade-state.json" \
      T3_STUB_ENV_AFTER_LINK_JSON="$work/all-reachable.json" \
      T3_STUB_SSH_RC=0 \
      T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com unchanged_access_tok" \
      T3_STUB_LINK_LOG="$work/unchanged-access-link.log" \
      "$work/t3-link" --force --access read-only orion 2>&1)"; then
      echo "torvalds: --force --access read-only succeeded when resulting access stayed full-access" >&2
      exit 1
    fi
    "$GREP_EXE" -Fq -- "unchanged_access_tok" "$work/unchanged-access-link.log"
    "$GREP_EXE" -Fq -- "access=full-access instead of requested --access read-only" <<<"$unchanged_access_out"

    "$JQ_EXE" '.[0].access = "read-only"' "$work/all-reachable.json" >"$work/orion-readonly.json"
    cp "$work/all-reachable.json" "$work/access-downgrade-ok.json"
    if T3_STUB_ENV_JSON="$work/access-downgrade-ok.json" \
      T3_STUB_ENV_AFTER_LINK_JSON="$work/orion-readonly.json" \
      T3_STUB_SSH_RC=0 \
      T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com readonly_ok_tok" \
      T3_STUB_CALLED_LOG="$work/readonly-calls.log" \
      T3_STUB_LINK_LOG="$work/readonly-link.log" \
      "$work/t3-link" --force --access read-only orion >/dev/null; then
      :
    else
      exit 1
    fi
    "$GREP_EXE" -Fq -- "--access read-only" "$work/readonly-link.log"
    # Single-peer link with explicit --access must reuse one post-link list (2 total: pre + post, not 3).
    test "$("$GREP_EXE" -c 'environment list' "$work/readonly-calls.log")" -eq 2

    # Batch --from with explicit --access must fail when upstream leaves an existing link at broader access,
    # must not unlink or leak the credential, and must pass when the target actually has the requested access.
    cp "$work/all-reachable.json" "$work/batch-full-access.json"
    if batch_mismatch_out="$(printf 'https://t3.orion.tailscale.jungbl33.com BATCH_SECRET_TOK\n' \
      | T3_STUB_ENV_JSON="$work/batch-full-access.json" \
        T3_STUB_UNLINK_LOG="$work/batch-unlink.log" \
        T3_STUB_CALLED_LOG="$work/batch-mismatch-calls.log" \
        "$work/t3-link" --from - --access read-only 2>&1)"; then
      echo "torvalds: --from - --access read-only succeeded despite existing full-access link" >&2
      exit 1
    fi
    test ! -s "$work/batch-unlink.log"
    "$GREP_EXE" -Fq -- "--force --access read-only orion" <<<"$batch_mismatch_out"
    if "$GREP_EXE" -Fq -- "BATCH_SECRET_TOK" <<<"$batch_mismatch_out"; then
      echo "torvalds: --from leaked pairing credential" >&2
      exit 1
    fi
    test "$("$GREP_EXE" -c 'environment list' "$work/batch-mismatch-calls.log")" -eq 1

    printf '%s\n' '[{"environmentId":"env_orion","label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"read-only","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' >"$work/only-orion-readonly.json"
    printf 'https://t3.orion.tailscale.jungbl33.com batch_ok_tok\n' >"$work/batch.txt"
    T3_STUB_ENV_JSON="$work/only-orion-readonly.json" \
      T3_STUB_CALLED_LOG="$work/batch-ok-calls.log" \
      "$work/t3-link" --from "$work/batch.txt" --access read-only >/dev/null
    test "$("$GREP_EXE" -c 'environment list' "$work/batch-ok-calls.log")" -eq 1

    printf '[]\n' >"$work/empty.json"
    if T3_STUB_ENV_JSON="$work/empty.json" "$work/t3-link" --status >/dev/null 2>&1; then
      echo "torvalds: --status succeeded with missing peers" >&2
      exit 1
    fi

    # Linking a single positional peer succeeds even when unrelated sibling peers are unlinked.
    cp "$work/empty.json" "$work/single-peer-state.json"
    printf '%s\n' '[{"environmentId":"env_orion","label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' >"$work/only-orion.json"
    T3_STUB_ENV_JSON="$work/single-peer-state.json" \
      T3_STUB_ENV_AFTER_LINK_JSON="$work/only-orion.json" \
      T3_STUB_SSH_RC=0 \
      T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com single_peer_tok" \
      "$work/t3-link" orion >/dev/null

    # t3 environment list errors must fail without claiming [NOT LINKED].
    if T3_STUB_ENV_RC=1 "$work/t3-link" --status >"$work/list-err-status.log" 2>&1; then
      echo "torvalds: --status succeeded when t3 environment list failed" >&2
      exit 1
    fi
    if "$GREP_EXE" -Fq "NOT LINKED" "$work/list-err-status.log"; then
      echo "torvalds: --status falsely claimed NOT LINKED on environment list failure" >&2
      exit 1
    fi
    if T3_STUB_ENV_RC=1 "$work/t3-link" --unlink orion >/dev/null 2>&1; then
      echo "torvalds: --unlink succeeded when t3 environment list failed" >&2
      exit 1
    fi

    # --force must preserve an existing link if acquiring a replacement pairing code fails.
    cp "$work/all-reachable.json" "$work/linked-with-id.json"
    if T3_STUB_ENV_JSON="$work/linked-with-id.json" T3_STUB_SSH_RC=1 T3_STUB_UNLINK_LOG="$work/unlink-fail.log" "$work/t3-link" --force orion >/dev/null 2>&1; then
      echo "torvalds: --force orion succeeded despite SSH failure in non-interactive mode" >&2
      exit 1
    fi
    test ! -s "$work/unlink-fail.log"

    # Mismatched URL or extra tokens from SSH auto-mint must be rejected without unlinking.
    local bad_ssh_out=""
    for bad_ssh_out in \
      "https://t3.neumann.tailscale.jungbl33.com wrong_host_code" \
      "https://t3.orion.tailscale.jungbl33.com extra_code trailing_tok"; do
      if T3_STUB_ENV_JSON="$work/linked-with-id.json" \
        T3_STUB_SSH_RC=0 \
        T3_STUB_SSH_OUT="$bad_ssh_out" \
        T3_STUB_UNLINK_LOG="$work/unlink-bad-ssh.log" \
        "$work/t3-link" --force orion >"$work/bad-ssh.log" 2>&1; then
        echo "torvalds: --force orion accepted malformed SSH pairing output" >&2
        exit 1
      fi
      if "$GREP_EXE" -Eq 'wrong_host_code|extra_code|trailing_tok|SSH_STDERR_SENTINEL' "$work/bad-ssh.log"; then
        echo "leaked SSH pairing output" >&2
        exit 1
      fi
    done
    test ! -s "$work/unlink-bad-ssh.log"

    # Only the canonical origin selects the peer, even with a colliding label.
    printf '%s\n' '[{"environmentId":"other","label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com.other"]},{"environmentId":"right","label":"renamed","urls":["HTTPS://T3.ORION.TAILSCALE.JUNGBL33.COM:443/path"]}]' >"$work/renamed.json"
    T3_STUB_ENV_JSON="$work/renamed.json" T3_STUB_UNLINK_LOG="$work/explicit.log" \
      "$work/t3-link" --unlink orion
    "$GREP_EXE" -q ' right$' "$work/explicit.log"
    "$JQ_EXE" '.[0:1]' "$work/renamed.json" >"$work/label-only.json"
    "$JQ_EXE" '.[0].urls = .[1].urls' "$work/renamed.json" >"$work/ambiguous.json"
    "$JQ_EXE" 'del(.[1].environmentId)' "$work/renamed.json" >"$work/missing-id.json"
    "$JQ_EXE" '.[1].environmentId = " "' "$work/renamed.json" >"$work/empty-id.json"
    "$JQ_EXE" '.[1].environmentId = 12' "$work/renamed.json" >"$work/numeric-id.json"
    for invalid in label-only ambiguous missing-id empty-id numeric-id; do
      for action in --unlink --force; do
        if T3_STUB_ENV_JSON="$work/$invalid.json" T3_STUB_UNLINK_LOG="$work/unsafe-unlink.log" \
          T3_STUB_SSH_RC=0 T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com unsafe" \
          T3_STUB_LINK_LOG="$work/unsafe-link.log" "$work/t3-link" "$action" orion >"$work/$invalid.log" 2>&1; then
          echo "accepted $invalid peer with $action" >&2
          exit 1
        fi
      done
    done
    test ! -s "$work/unsafe-unlink.log"
    test ! -s "$work/unsafe-link.log"
    "$GREP_EXE" -Fq 'label-only' "$work/label-only.log"
    "$GREP_EXE" -Fq 'ambiguous' "$work/ambiguous.log"

    # A rejected code leaves the active environment intact and cannot echo the code.
    if T3_STUB_ENV_JSON="$work/linked-with-id.json" T3_STUB_REJECT_CODE=1 \
      T3_STUB_SSH_RC=0 T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com REJECTED_SECRET" \
      T3_STUB_UNLINK_LOG="$work/pre-unlink.log" T3_STUB_LINK_LOG="$work/rejected-link.log" \
      "$work/t3-link" --force orion >"$work/rejected.log" 2>&1; then
      echo "rejected replacement succeeded" >&2
      exit 1
    fi
    "$GREP_EXE" -q 'REJECTED_SECRET' "$work/rejected-link.log"
    if "$GREP_EXE" -Eq 'REJECTED_SECRET|SSH_STDERR_SENTINEL' "$work/rejected.log"; then exit 1; fi
    test ! -s "$work/pre-unlink.log"

    "$JQ_EXE" '.[0].expiresAt = "2028-01-01T00:00:00Z"' "$work/all-reachable.json" >"$work/replaced.json"
    T3_STUB_ENV_JSON="$work/linked-with-id.json" T3_STUB_ENV_AFTER_LINK_JSON="$work/replaced.json" \
      T3_STUB_SSH_RC=0 T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com fresh_code_123" \
      T3_STUB_UNLINK_LOG="$work/pre-unlink.log" T3_STUB_LINK_LOG="$work/link-ok.log" \
      "$work/t3-link" --force orion >"$work/replaced-status.log"
    test ! -s "$work/pre-unlink.log"
    "$GREP_EXE" -Fq -- "fresh_code_123" "$work/link-ok.log"
    "$GREP_EXE" -Fq -- "expires=2028-01-01T00:00:00Z" "$work/replaced-status.log"

    # Exercise terminal echo and the invalid pasted URL diagnostic together.
    T3_STUB_ENV_JSON="$work/empty.json" "$PYTHON3_EXE" - "$work/t3-link" <<'PY'
import os, pty, select, subprocess, sys
master, slave = pty.openpty()
with subprocess.Popen([sys.argv[1], "neumann"], stdin=slave, stdout=slave, stderr=slave) as child:
    output = b""
    while b"Enter to skip): " not in output:
        assert select.select([master], [], [], 5)[0], "missing paste prompt"
        output += os.read(master, 4096)
    os.write(master, b"MANUAL_SENTINEL not-a-url\n")
    assert child.wait(timeout=5) == 1
    while select.select([master], [], [], 0)[0]:
        output += os.read(master, 4096)
    assert b"does not match" in output and b"MANUAL_SENTINEL" not in output
PY

    code_line="$(T3_STUB_CODE_LOG="$work/code-args.log" "$work/t3-link" --code --label testpeer)"
    test "$code_line" = "https://t3.torvalds.tailscale.jungbl33.com pair_stub_tok"
    test "$(cat "$work/code-args.log")" = "--log-level error auth pairing create --base-dir /home/jungblee/.t3 --ttl 15m --label testpeer --json"
  )

  # Host wiring check of host-setup-t3-link on Orion (port 39773 and peers).
  (
    local exe="$ORION_T3_LINK_EXE"
    local work="$PWD/t3-link-orion"
    local code_line=""
    prepare_t3_link_harness "$work" "$exe" 39773 "/home/jungblee/.local/state/t3code/orion"

    printf '%s\n' '[{"environmentId":"env_neumann","label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"environmentId":"env_torvalds","label":"torvalds","urls":["https://t3.torvalds.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"environmentId":"env_turing","label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' >"$work/all-reachable.json"
    T3_STUB_ENV_JSON="$work/all-reachable.json" "$work/t3-link" --status --strict >/dev/null

    code_line="$(T3_STUB_CODE_LOG="$work/code-args.log" "$work/t3-link" --code --label testpeer)"
    test "$code_line" = "https://t3.orion.tailscale.jungbl33.com pair_stub_tok"
    test "$(cat "$work/code-args.log")" = "--log-level error auth pairing create --base-dir /home/jungblee/.local/state/t3code/orion --ttl 15m --label testpeer --json"
  )
}

prepare_t3_connect_harness() {
  local work="$1"
  local exe="$2"
  local expected_base_dir="$3"
  mkdir -p "$work/stubs"
  cat >"$work/stubs/systemctl" <<EOF
#!${RUNTIME_SHELL}
case "\$2" in
  is-active) echo active ;;
  restart) printf '%s\n' "\$*" >> "$work/restarts.log" ;;
esac
EOF
  printf '#!%s\necho "${T3_STUB_UID:-1000}"\n' "$RUNTIME_SHELL" >"$work/stubs/id"
  printf '#!%s\nEXPECTED_BASE_DIR=%q\n' "$RUNTIME_SHELL" "$expected_base_dir" >"$work/stubs/t3"
  cat >>"$work/stubs/t3" <<'SH'
if [ -n "${T3_STUB_CALLED_LOG:-}" ]; then
  printf '%s\n' "$*" >>"$T3_STUB_CALLED_LOG"
fi
has_base_dir_and_json() {
  local found_dir=0 found_json=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --base-dir)
        shift
        [ "${1:-}" = "$EXPECTED_BASE_DIR" ] && found_dir=1
        ;;
      --json) found_json=1 ;;
    esac
    shift || true
  done
  [ "$found_dir" -eq 1 ] && [ "$found_json" -eq 1 ]
}
if [ "$#" -ge 2 ] && [ "$1" = "connect" ] && [ "$2" = "status" ]; then
  if ! has_base_dir_and_json "$@"; then
    echo "connect status missing expected --base-dir $EXPECTED_BASE_DIR and --json: $*" >&2
    exit 98
  fi
  if [ "${T3_STUB_CONNECT_STATUS_RC:-0}" -ne 0 ]; then
    echo "stub connect status error" >&2
    exit "$T3_STUB_CONNECT_STATUS_RC"
  fi
  if [ -n "${T3_STUB_PROBES:-}" ]; then
    echo probe >> "$T3_STUB_PROBES"
    if [ -f "$T3_STUB_CONNECT_LINK_LOG" ]; then sleep 4; fi
  fi
  exec cat "$T3_STUB_CONNECT_JSON"
fi
if [ "$#" -ge 2 ] && [ "$1" = "connect" ] && [ "$2" = "link" ]; then
  if [ -n "${T3_STUB_CONNECT_LINK_LOG:-}" ]; then
    printf '%s\n' "$*" >>"$T3_STUB_CONNECT_LINK_LOG"
  fi
  if [ -n "${T3_STUB_CONNECT_AFTER_JSON:-}" ] && [ -n "${T3_STUB_CONNECT_JSON:-}" ]; then
    cp "$T3_STUB_CONNECT_AFTER_JSON" "$T3_STUB_CONNECT_JSON"
  fi
  exit 0
fi
echo "unexpected t3-connect stub call: $*" >&2
exit 99
SH
  chmod +x "$work/stubs/id" "$work/stubs/systemctl" "$work/stubs/t3"
  patch_t3_wrapper "$exe" "$work/stubs" "$work/t3-connect"
  # Shorten the 15s wait budget only in the test copy so bounded-wait tests don't sleep 15s in CI.
  "$PYTHON3_EXE" - "$work/t3-connect" <<'PY'
import sys
from pathlib import Path

p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
assert "deadline=$((SECONDS + 15))" in text and "timed out after 15s" in text
p.write_text(
    text.replace("deadline=$((SECONDS + 15))", "deadline=$((SECONDS + 2))", 1)
        .replace("timed out after 15s", "timed out after 2s", 1),
    encoding="utf-8",
)
PY
}

run_t3_connect_tests() {
  # Behavioral check of host-setup-t3-connect (full on Torvalds).
  (
    local exe="$TORVALDS_T3_CONNECT_EXE"
    local work="$PWD/t3-connect-torvalds"
    local bad_args="" failing="" rc=0
    for bad_args in "--bogus" "--status --force" "--status --headless"; do
      # shellcheck disable=SC2086
      if "$exe" $bad_args >/dev/null 2>&1; then
        echo "torvalds: host-setup-t3-connect accepted $bad_args" >&2
        exit 1
      else
        rc=$?
        test "$rc" -eq 2
      fi
    done

    prepare_t3_connect_harness "$work" "$exe" "/home/jungblee/.t3"

    printf '{"desired":true,"authenticated":true,"linked":true,"revoked":false,"relayUrl":"https://relay.t3.codes","relayClient":{"status":"available"},"linkMode":"managed","reachability":{"status":"reachable"}}\n' >"$work/reachable.json"
    printf '{"desired":false,"authenticated":false,"linked":false,"revoked":false,"relayUrl":null,"relayClient":{"status":"available"},"linkMode":"managed","reachability":null}\n' >"$work/unlinked.json"
    "$JQ_EXE" '.revoked = true' "$work/reachable.json" >"$work/revoked.json"
    if root_connect_out="$(T3_STUB_UID=0 T3_STUB_CALLED_LOG="$work/root-connect-status.log" T3_STUB_CONNECT_JSON="$work/reachable.json" "$work/t3-connect" --status 2>&1)"; then
      echo "torvalds: host-setup-t3-connect --status succeeded as root" >&2
      exit 1
    fi
    "$GREP_EXE" -Fq -- "without sudo" <<<"$root_connect_out"
    test ! -e "$work/root-connect-status.log"
    T3_STUB_CONNECT_JSON="$work/reachable.json" "$work/t3-connect" --status >/dev/null
    "$JQ_EXE" '.linkMode = "publish_only" | .reachability = null' "$work/reachable.json" >"$work/publish.json"
    T3_STUB_CONNECT_JSON="$work/publish.json" "$work/t3-connect" --status >/dev/null
    # Representative Connect JSON schema failures (empty, wrong scalar type, missing field,
    # invalid enum, nested field type, trailing second JSON value) must fail closed without linking.
    for change in '{}' '.desired = "true"' 'del(.linked)' '.linkMode = "other"' \
      '.relayClient.status = "other"' '.reachability.status = true' '., .'; do
      "$JQ_EXE" "$change" "$work/reachable.json" >"$work/malformed.json"
      for flags in --status ""; do
        if T3_STUB_CONNECT_JSON="$work/malformed.json" T3_STUB_CONNECT_LINK_LOG="$work/malformed-links.log" \
          "$work/t3-connect" ${flags:+"$flags"} >/dev/null 2>&1; then
          echo "accepted malformed Connect data ($change, $flags)" >&2
          exit 1
        fi
      done
    done
    "$JQ_EXE" 'del(.reachability)' "$work/reachable.json" >"$work/malformed.json"
    if T3_STUB_CONNECT_JSON="$work/malformed.json" T3_STUB_CONNECT_LINK_LOG="$work/malformed-links.log" \
      "$work/t3-connect" --force >/dev/null 2>&1; then
      echo "accepted malformed Connect data on --force" >&2
      exit 1
    fi
    test ! -s "$work/malformed-links.log"
    test ! -s "$work/restarts.log"
    for failing in unlinked revoked; do
      if T3_STUB_CONNECT_JSON="$work/$failing.json" "$work/t3-connect" --status >/dev/null 2>&1; then
        echo "torvalds: --status succeeded for $failing state" >&2
        exit 1
      fi
    done

    cp "$work/unlinked.json" "$work/state.json"
    T3_STUB_CONNECT_JSON="$work/state.json" \
      T3_STUB_CONNECT_AFTER_JSON="$work/reachable.json" \
      T3_STUB_CONNECT_LINK_LOG="$work/links.log" \
      "$work/t3-connect" >/dev/null
    "$GREP_EXE" -q '^connect link --base-dir /home/jungblee/\.t3$' "$work/links.log"
    "$GREP_EXE" -q '^--user restart t3code\.service$' "$work/restarts.log"

    # t3 connect status failure must report unobservable (not synthetic linked=false) and fail closed without linking.
    local status_err_out=""
    if status_err_out="$(T3_STUB_CONNECT_STATUS_RC=1 "$work/t3-connect" --status 2>&1)"; then
      echo "torvalds: t3-connect --status succeeded when connect status failed" >&2
      exit 1
    fi
    "$GREP_EXE" -Fq -- 'unobservable' <<<"$status_err_out"
    if "$GREP_EXE" -Fq -- 'linked=false' <<<"$status_err_out"; then
      echo "torvalds: t3-connect --status fabricated linked=false on error: $status_err_out" >&2
      exit 1
    fi
    if T3_STUB_CONNECT_STATUS_RC=1 T3_STUB_CONNECT_LINK_LOG="$work/err-links.log" "$work/t3-connect" >/dev/null 2>&1; then
      echo "torvalds: t3-connect setup succeeded when connect status failed" >&2
      exit 1
    fi
    test ! -s "$work/err-links.log"

    # Empty string relayUrl must not shift relayClient.status into relayUrl.
    "$JQ_EXE" '.relayUrl = ""' "$work/reachable.json" >"$work/empty-relay.json"
    local empty_relay_out=""
    empty_relay_out="$(T3_STUB_CONNECT_JSON="$work/empty-relay.json" "$work/t3-connect" --status 2>&1)"
    "$GREP_EXE" -Eq '^[[:space:]]*relay:[[:space:]]+not provisioned[[:space:]]+\(client=available\)[[:space:]]*$' <<<"$empty_relay_out"
    "$GREP_EXE" -Eq '^[[:space:]]*reach:[[:space:]]+reachable[[:space:]]*$' <<<"$empty_relay_out"

    # A slow post-link status must consume the wait budget, with no final re-probe.
    local started=$SECONDS
    if T3_STUB_CONNECT_JSON="$work/unlinked.json" T3_STUB_PROBES="$work/probes" \
      T3_STUB_CONNECT_LINK_LOG="$work/slow-link.log" \
      timeout 6 "$work/t3-connect" >"$work/slow.log" 2>&1; then
      echo "slow connect status unexpectedly passed" >&2
      exit 1
    else
      test "$?" -eq 1
    fi
    test "$((SECONDS - started))" -le 5
    test "$(wc -l < "$work/probes")" -eq 2
    "$GREP_EXE" -q 'timed out after 2s' "$work/slow.log"
    "$GREP_EXE" -q 'unobservable' "$work/slow.log"
  )

  # Host wiring check of host-setup-t3-connect on Orion (/home/jungblee/.local/state/t3code/orion).
  (
    local exe="$ORION_T3_CONNECT_EXE"
    local work="$PWD/t3-connect-orion"
    prepare_t3_connect_harness "$work" "$exe" "/home/jungblee/.local/state/t3code/orion"

    printf '{"desired":true,"authenticated":true,"linked":true,"revoked":false,"relayUrl":"https://relay.t3.codes","relayClient":{"status":"available"},"linkMode":"managed","reachability":{"status":"reachable"}}\n' >"$work/reachable.json"
    printf '{"desired":false,"authenticated":false,"linked":false,"revoked":false,"relayUrl":null,"relayClient":{"status":"available"},"linkMode":"managed","reachability":null}\n' >"$work/unlinked.json"
    cp "$work/unlinked.json" "$work/state.json"
    T3_STUB_CONNECT_JSON="$work/state.json" \
      T3_STUB_CONNECT_AFTER_JSON="$work/reachable.json" \
      T3_STUB_CONNECT_LINK_LOG="$work/links.log" \
      "$work/t3-connect" >/dev/null
    "$GREP_EXE" -q '^connect link --base-dir /home/jungblee/\.local/state/t3code/orion$' "$work/links.log"
    "$GREP_EXE" -q '^--user restart t3code\.service$' "$work/restarts.log"
  )
}

case "${1:-}" in
  t3-link) run_t3_link_tests ;;
  t3-connect) run_t3_connect_tests ;;
  *)
    echo "usage: t3-setup-test.sh <t3-link|t3-connect>" >&2
    exit 2
    ;;
esac
