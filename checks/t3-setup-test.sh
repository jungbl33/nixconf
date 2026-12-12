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
  mkdir -p "$work/stubs"
  printf '#!%s\nprintf "active\\n"\n' "$RUNTIME_SHELL" >"$work/stubs/systemctl"
  printf '#!%s\nprintf "LISTEN 0 128 127.0.0.1:%s 0.0.0.0:*\\n"\n' \
    "$RUNTIME_SHELL" "$port" >"$work/stubs/ss"
  printf '#!%s\n' "$RUNTIME_SHELL" >"$work/stubs/ssh"
  cat >>"$work/stubs/ssh" <<'SH'
if [ -n "${T3_STUB_SSH_OUT:-}" ]; then
  printf '%s\n' "$T3_STUB_SSH_OUT"
fi
exit "${T3_STUB_SSH_RC:-1}"
SH
  printf '#!%s\n' "$RUNTIME_SHELL" >"$work/stubs/t3"
  cat >>"$work/stubs/t3" <<'SH'
if [ "$#" -ge 4 ] && [ "$3" = "environment" ] && [ "$4" = "list" ]; then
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
  if [ -n "${T3_STUB_ENV_AFTER_LINK_JSON:-}" ] && [ -n "${T3_STUB_ENV_JSON:-}" ]; then
    cp "$T3_STUB_ENV_AFTER_LINK_JSON" "$T3_STUB_ENV_JSON"
  fi
  exit 0
fi
if [ "$#" -ge 5 ] && [ "$3" = "auth" ] && [ "$4" = "pairing" ] && [ "$5" = "create" ]; then
  printf '{"credential":"pair_stub_tok"}\n'
  exit 0
fi
echo "unexpected t3-link stub call: $*" >&2
exit 99
SH
  chmod +x "$work/stubs/systemctl" "$work/stubs/ss" "$work/stubs/ssh" "$work/stubs/t3"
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

    prepare_t3_link_harness "$work" "$exe" 3773

    printf '%s\n' '[{"label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' >"$work/all-reachable.json"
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
    if T3_STUB_ENV_JSON="$work/one-revoked.json" "$work/t3-link" --status --strict >/dev/null 2>&1; then
      echo "torvalds: --status --strict succeeded with unrecognized peer status" >&2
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
    "$GREP_EXE" -Fq -- "env_revoked" "$work/revoked-unlink.log"
    "$GREP_EXE" -Fq -- "relink_revoked_tok" "$work/revoked-link.log"

    # Empty string status must not shift environmentId into status during jq parsing.
    printf '%s\n' '[{"environmentId":"env_empty","label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"","expiresAt":"","status":""}]' >"$work/empty-status.json"
    empty_status_out="$(T3_STUB_ENV_JSON="$work/empty-status.json" "$work/t3-link" --status 2>&1 || true)"
    "$GREP_EXE" -Fq -- '[INVALID (unknown)]' <<<"$empty_status_out"
    if "$GREP_EXE" -Fq -- 'env_empty' <<<"$empty_status_out"; then
      echo "torvalds: empty status shifted environmentId into status: $empty_status_out" >&2
      exit 1
    fi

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
    printf '%s\n' '[{"environmentId":"env_orion","label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' >"$work/linked-with-id.json"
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
        "$work/t3-link" --force orion >/dev/null 2>&1; then
        echo "torvalds: --force orion accepted malformed SSH pairing output: $bad_ssh_out" >&2
        exit 1
      fi
    done
    test ! -s "$work/unlink-bad-ssh.log"

    # --force unlinks existing environmentId only after acquiring a replacement pairing code.
    T3_STUB_ENV_JSON="$work/linked-with-id.json" \
      T3_STUB_SSH_RC=0 \
      T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com fresh_code_123" \
      T3_STUB_UNLINK_LOG="$work/unlink-ok.log" \
      T3_STUB_LINK_LOG="$work/link-ok.log" \
      "$work/t3-link" --force orion >/dev/null
    "$GREP_EXE" -Fq -- "env_orion" "$work/unlink-ok.log"
    "$GREP_EXE" -Fq -- "fresh_code_123" "$work/link-ok.log"

    code_line="$("$work/t3-link" --code --label testpeer)"
    test "$code_line" = "https://t3.torvalds.tailscale.jungbl33.com pair_stub_tok"
  )

  # Host wiring check of host-setup-t3-link on Orion (port 39773 and peers).
  (
    local exe="$ORION_T3_LINK_EXE"
    local work="$PWD/t3-link-orion"
    local code_line=""
    prepare_t3_link_harness "$work" "$exe" 39773

    printf '%s\n' '[{"label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"torvalds","urls":["https://t3.torvalds.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' >"$work/all-reachable.json"
    T3_STUB_ENV_JSON="$work/all-reachable.json" "$work/t3-link" --status --strict >/dev/null

    code_line="$("$work/t3-link" --code --label testpeer)"
    test "$code_line" = "https://t3.orion.tailscale.jungbl33.com pair_stub_tok"
  )
}

prepare_t3_connect_harness() {
  local work="$1"
  local exe="$2"
  mkdir -p "$work/stubs"
  cat >"$work/stubs/systemctl" <<EOF
#!${RUNTIME_SHELL}
case "\$2" in
  is-active) exit 0 ;;
  restart) printf '%s\n' "\$*" >> "$work/restarts.log" ;;
esac
EOF
  printf '#!%s\n' "$RUNTIME_SHELL" >"$work/stubs/t3"
  cat >>"$work/stubs/t3" <<'SH'
if [ "$#" -ge 2 ] && [ "$1" = "connect" ] && [ "$2" = "status" ]; then
  if [ "${T3_STUB_CONNECT_STATUS_RC:-0}" -ne 0 ]; then
    echo "stub connect status error" >&2
    exit "$T3_STUB_CONNECT_STATUS_RC"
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
  chmod +x "$work/stubs/systemctl" "$work/stubs/t3"
  patch_t3_wrapper "$exe" "$work/stubs" "$work/t3-connect"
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

    prepare_t3_connect_harness "$work" "$exe"

    printf '{"desired":true,"authenticated":true,"linked":true,"revoked":false,"relayUrl":"https://relay.t3.codes","relayClient":{"status":"available"},"linkMode":"managed","reachability":{"status":"reachable"}}\n' >"$work/reachable.json"
    printf '{"desired":false,"authenticated":false,"linked":false,"revoked":false,"relayUrl":null,"relayClient":{"status":"available"},"linkMode":"managed","reachability":null}\n' >"$work/unlinked.json"
    printf '{"desired":true,"authenticated":true,"linked":true,"revoked":true,"relayUrl":"https://relay.t3.codes","relayClient":{"status":"available"},"linkMode":"managed","reachability":null}\n' >"$work/revoked.json"
    T3_STUB_CONNECT_JSON="$work/reachable.json" "$work/t3-connect" --status >/dev/null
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
    printf '{"desired":true,"authenticated":true,"linked":true,"revoked":false,"relayUrl":"","relayClient":{"status":"available"},"linkMode":"managed","reachability":{"status":"reachable"}}\n' >"$work/empty-relay.json"
    local empty_relay_out=""
    empty_relay_out="$(T3_STUB_CONNECT_JSON="$work/empty-relay.json" "$work/t3-connect" --status 2>&1)"
    "$GREP_EXE" -Fq -- 'relay:     not provisioned (client=available)' <<<"$empty_relay_out"
    "$GREP_EXE" -Fq -- 'reach:     reachable' <<<"$empty_relay_out"
  )

  # Host wiring check of host-setup-t3-connect on Orion (/home/jungblee/.local/state/t3code/orion).
  (
    local exe="$ORION_T3_CONNECT_EXE"
    local work="$PWD/t3-connect-orion"
    prepare_t3_connect_harness "$work" "$exe"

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
