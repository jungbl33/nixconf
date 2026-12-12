#!/usr/bin/env bash
set -euo pipefail

expect_exit() {
  local expected="$1" label="$2"
  shift 2
  local actual=0
  "$@" >/dev/null 2>&1 || actual=$?
  if [ "$actual" -ne "$expected" ]; then
    echo "$label: expected exit $expected, got $actual" >&2
    exit 1
  fi
}

test_dispatcher() {
  local home_dir="$PWD/home-dispatcher"
  mkdir -p "$home_dir"

  local list_out help_out list_sub_out help_sub_out help_flag_out
  list_out="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup)"
  help_out="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup --help)"
  list_sub_out="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup list)"
  help_sub_out="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup help)"

  test "$help_out" = "$list_out"
  test "$list_sub_out" = "$list_out"
  test "$help_sub_out" = "$help_out"

  local direct_help="" full_help="" help_short=""
  direct_help="$(HOME="$home_dir" PATH="$TORVALDS_BIN" "$FIRST_CMD" --help)"
  full_help="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup "$FIRST_CMD" --help)"
  help_short="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup help "$FIRST_SHORT")"
  test "$full_help" = "$direct_help"
  test "$help_short" = "$direct_help"
  help_flag_out="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup help --help)"
  test "$help_flag_out" = "$help_out"

  if HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup nonexistent-command >/dev/null 2>&1; then
    echo "host-setup accepted nonexistent-command" >&2
    exit 1
  fi

  expect_exit 2 "host-setup status --bogus" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup status --bogus

  # Test aggregate `host-setup status` / `host-setup --status` with isolated stubs.
  local status_stub_dir="$PWD/status-stubs" name
  mkdir -p "$status_stub_dir"
  for name in alpha beta; do
    printf '#!%s\n# host-setup: %s stub\n' "$RUNTIME_SHELL" "$name" > "$status_stub_dir/host-setup-$name"
    cat >> "$status_stub_dir/host-setup-$name" <<'SH'
if [[ $# != 1 || $1 != --status ]]; then
  echo "$0 expected exactly --status" >&2
  exit 99
fi
SH
    chmod +x "$status_stub_dir/host-setup-$name"
  done

  local status_ok_out status_flag_out status_fail_out
  status_ok_out="$(HOME="$home_dir" PATH="$status_stub_dir" "$TORVALDS_BIN/host-setup" status)"
  status_flag_out="$(HOME="$home_dir" PATH="$status_stub_dir" "$TORVALDS_BIN/host-setup" --status)"
  test "$status_ok_out" = "$status_flag_out"
  grep -Fq -- '[PASS] host-setup-alpha' <<<"$status_ok_out"
  grep -Fq -- '[PASS] host-setup-beta' <<<"$status_ok_out"

  echo 'exit 1' >> "$status_stub_dir/host-setup-alpha"
  if status_fail_out="$(HOME="$home_dir" PATH="$status_stub_dir" "$TORVALDS_BIN/host-setup" status)"; then
    echo "host-setup status succeeded with a failing stub" >&2
    exit 1
  fi
  grep -Fq -- '[FAIL] host-setup-alpha' <<<"$status_fail_out"
  grep -Fq -- '[PASS] host-setup-beta' <<<"$status_fail_out"
  grep -Fq -- "for: alpha" <<<"$status_fail_out"
  rm -rf "$status_stub_dir"

  # Execute-only (0111) scripts on PATH must not abort `host-setup` under set -e.
  local stub_dir="$PWD/unreadable-stub" stub_out
  mkdir -p "$stub_dir"
  printf '#!/bin/sh\nexit 0\n' > "$stub_dir/host-setup-unreadable"
  chmod 0111 "$stub_dir/host-setup-unreadable"
  stub_out="$(HOME="$home_dir" PATH="$stub_dir:$TORVALDS_BIN" host-setup)"
  chmod 0644 "$stub_dir/host-setup-unreadable"
  rm -rf "$stub_dir"
  grep -qE 'host-setup-unreadable[[:space:]]+\(no description\)' <<<"$stub_out"
}

test_cli_flags() {
  local home_dir="$PWD/home-cli-flags"
  mkdir -p "$home_dir"

  local setup_cmd
  for setup_cmd in \
    host-setup-tailscale \
    host-setup-onepassword \
    host-setup-ai \
    host-setup-gh \
    host-setup-grok-bot \
    host-setup-gui-apps; do
    expect_exit 2 "torvalds: $setup_cmd --bogus-flag" \
      env HOME="$home_dir" PATH="$TORVALDS_BIN" "$setup_cmd" --bogus-flag
  done

  expect_exit 2 "torvalds: host-setup-tailscale --status --force" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-tailscale --status --force
  expect_exit 2 "torvalds: host-setup-tailscale --status -- --qr" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-tailscale --status -- --qr
  expect_exit 2 "torvalds: host-setup-fingerprint --status --bogus" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-fingerprint --status --bogus
  expect_exit 2 "torvalds: host-setup-fingerprint --list --status" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-fingerprint --list --status
  expect_exit 2 "torvalds: host-setup-fingerprint --verify --force" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-fingerprint --verify --force
  expect_exit 2 "torvalds: host-setup-fingerprint -f (empty)" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-fingerprint -f ""
  expect_exit 2 "torvalds: host-setup-fingerprint -f --status" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-fingerprint -f --status
  expect_exit 2 "torvalds: host-setup-gh --status --" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-gh --status --
  expect_exit 2 "orion: host-setup-onepassword --bogus-flag" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-onepassword" --bogus-flag
  expect_exit 2 "orion: host-setup-onepassword --status --force" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-onepassword" --status --force
  expect_exit 2 "orion: host-setup-t3-pair --ttl 5m --status" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-t3-pair" --ttl 5m --status
  expect_exit 2 "neumann: host-setup-sober --status --update" \
    env HOME="$home_dir" PATH="$NEUMANN_BIN" "$NEUMANN_BIN/host-setup-sober" --status --update
  expect_exit 2 "neumann: host-setup-sober --update --force" \
    env HOME="$home_dir" PATH="$NEUMANN_BIN" "$NEUMANN_BIN/host-setup-sober" --update --force
}

test_ai_and_gh() {
  local agy_home="$PWD/agy-torvalds" default_agy_out="" default_agy_rc=0
  mkdir -p "$agy_home/home" "$agy_home/bin"
  # Without ANTIGRAVITY_BIN or agy on PATH, host-setup-ai must still resolve its
  # default store-backed antigravity-cli executable.
  default_agy_out="$(env -u ANTIGRAVITY_BIN HOME="$agy_home/home" PATH="$TORVALDS_BIN" \
    host-setup-ai --agy --status 2>&1)" || default_agy_rc=$?
  test "$default_agy_rc" -eq 1
  grep -Fq -- 'agy CLI:   not signed in' <<<"$default_agy_out"

  printf '#!%s\n[ "$1" = "usage" ] && exit 0\nexit 1\n' \
    "$RUNTIME_SHELL" > "$agy_home/bin/agy"
  chmod +x "$agy_home/bin/agy"
  expect_exit 1 "torvalds: host-setup-ai --agy --status (missing T3 token)" \
    env HOME="$agy_home/home" PATH="$TORVALDS_BIN" ANTIGRAVITY_BIN="$agy_home/bin/agy" \
    host-setup-ai --agy --status

  mkdir -p "$agy_home/home/.t3/userdata/providers/antigravity/inst1/antigravity-acp"
  printf 'tok\n' > "$agy_home/home/.t3/userdata/providers/antigravity/inst1/antigravity-acp/antigravity-oauth-token"
  printf '#!%s\nexit 1\n' "$RUNTIME_SHELL" > "$agy_home/bin/agy-unauth"
  chmod +x "$agy_home/bin/agy-unauth"
  expect_exit 1 "torvalds: host-setup-ai --agy --status (unauthenticated CLI with T3 token)" \
    env HOME="$agy_home/home" PATH="$TORVALDS_BIN" ANTIGRAVITY_BIN="$agy_home/bin/agy-unauth" \
    host-setup-ai --agy --status
  HOME="$agy_home/home" PATH="$TORVALDS_BIN" ANTIGRAVITY_BIN="$agy_home/bin/agy" \
    host-setup-ai --agy --status >/dev/null

  printf '#!%s\nexit 0\n' "$RUNTIME_SHELL" > "$agy_home/bin/nonexec-agy"
  chmod 0644 "$agy_home/bin/nonexec-agy"
  local nonexec_agy_rc=0
  HOME="$agy_home/home" PATH="$TORVALDS_BIN" ANTIGRAVITY_BIN="$agy_home/bin/nonexec-agy" \
    host-setup-ai --agy >"$agy_home/nonexec.out" 2>"$agy_home/nonexec.err" || nonexec_agy_rc=$?
  test "$nonexec_agy_rc" -eq 1
  grep -Fq -- "agy binary is not executable" "$agy_home/nonexec.err"
  grep -Fq -- "not executable" "$agy_home/nonexec.out"
  if grep -Fq -- "Launching agy" "$agy_home/nonexec.out" "$agy_home/nonexec.err"; then
    echo "host-setup-ai attempted to launch non-executable ANTIGRAVITY_BIN" >&2
    exit 1
  fi
  rm -rf "$agy_home"

  expect_exit 1 "host-setup-gh --status (empty HOME)" \
    env HOME="$PWD/empty-gh" PATH="$TORVALDS_BIN" host-setup-gh --status
}

run_onepassword_agent_case() {
  local op_ws="$1" case_name="$2" mode="$3" expected_rc="$4" expected_text="$5"
  local case_dir="$op_ws/$case_name"
  local agent_pid="" actual=0 status_out=""
  (
    set -euo pipefail
    trap 'if [ -n "$agent_pid" ]; then kill "$agent_pid" 2>/dev/null || true; wait "$agent_pid" 2>/dev/null || true; fi' EXIT
    mkdir -p "$case_dir/home/.1password"
    python3 "$MOCK_SSH_AGENT_PY" \
      "$case_dir/home/.1password/agent.sock" \
      "$case_dir/ready" \
      "$EXPECTED_SIGNING_KEY" \
      "git signing key" \
      "$mode" &
    agent_pid=$!
    local i=0
    while [ ! -f "$case_dir/ready" ]; do
      if ! kill -0 "$agent_pid" 2>/dev/null; then
        echo "mock ssh agent exited early for $mode" >&2
        exit 1
      fi
      i=$((i + 1))
      if [ "$i" -ge 100 ]; then
        echo "timed out waiting for mock ssh agent ($mode)" >&2
        exit 1
      fi
      sleep 0.05
    done
    status_out="$(HOME="$case_dir/home" PATH="$MOCK_OP_BIN:$TORVALDS_BIN" host-setup-onepassword --status 2>&1)" || actual=$?
    if [ "$actual" -ne "$expected_rc" ]; then
      echo "torvalds: host-setup-onepassword --status ($mode) expected exit $expected_rc, got $actual: $status_out" >&2
      exit 1
    fi
    grep -Fq -- "$expected_text" <<<"$status_out"
  )
}

test_onepassword_agent() {
  local op_ws="$PWD/onepassword-torvalds"
  mkdir -p "$op_ws/empty-home"
  expect_exit 1 "torvalds: host-setup-onepassword --status (missing agent socket with active op)" \
    env HOME="$op_ws/empty-home" PATH="$MOCK_OP_BIN:$TORVALDS_BIN" host-setup-onepassword --status

  run_onepassword_agent_case "$op_ws" "exact" "exact" 0 'JJ signing key:   exposed'
  run_onepassword_agent_case "$op_ws" "mismatch" "mismatch" 1 'JJ signing key:   not exposed by 1Password agent'
  rm -rf "$op_ws"
}

test_status_probes() {
  python3 - "$PWD/status-probes" <<'PY'
import json
import os
from pathlib import Path
import socket
import subprocess
import sys

work = Path(sys.argv[1])
orion_work = work / "orion"
probe_bins = json.loads(os.environ["PROBE_BINS"])
stubs = work / "bin"
stubs.mkdir(parents=True)
home = work / "home"
(home / ".1password").mkdir(parents=True)
with socket.socket(socket.AF_UNIX) as agent:
    agent.bind(str(home / ".1password/agent.sock"))

def stub(name, script):
    path = stubs / name
    path.write_text(f"#!{os.environ['RUNTIME_SHELL']}\n{script}\n")
    path.chmod(0o700)

def wrapper(name, *dependencies, host="TORVALDS_BIN"):
    # Redirect dependencies in the installed application, independent of
    # how writeShellApplication quotes or exports PATH and runtimeEnv.
    installed = Path(os.environ[host]) / f"host-setup-{name}"
    source = installed.read_text()
    for dependency in dependencies:
        directory = probe_bins[dependency]
        assert directory in source, f"cannot isolate {dependency} in {installed}"
        source = source.replace(directory, str(stubs))
    root = work
    if host == "ORION_BIN":
        root = orion_work
        source = source.replace(os.environ["ORION_HOME"], str(root))
    path = root / installed.name
    path.write_text(source)
    path.chmod(0o700)
    return path

def check(exe, args, expected, **flags):
    result = subprocess.run([exe, *args], env={**os.environ, "HOME": str(home), **flags},
                            text=True, capture_output=True, timeout=10)
    assert result.returncode == expected, (exe, args, flags, result)
    return result.stdout

stub("sudo", 'exec "$@"')
stub("tailscale", """
if [ -n "${TAILSCALE_LOG:-}" ]; then
  printf '%s\\n' "$*" >> "$TAILSCALE_LOG"
fi
case "$1" in
  status)
    if [ -n "${TAILSCALE_ENROLLED_FLAG:-}" ] && [ ! -f "$TAILSCALE_ENROLLED_FLAG" ]; then
      echo '{"BackendState":"NeedsLogin"}'
      exit 0
    fi
    echo '{"BackendState":"Running","Self":{"HostName":"torvalds"}}'
    exit "${STATUS_RC:-0}"
    ;;
  up)
    if [ -n "${TAILSCALE_ENROLLED_FLAG:-}" ]; then
      touch "$TAILSCALE_ENROLLED_FLAG"
    fi
    exit 0
    ;;
  set)
    exit "${SET_RC:-0}"
    ;;
  *)
    exit 99
    ;;
esac""")
tailscale = wrapper("tailscale", "tailscale")
check(tailscale, ["--status"], 0, STATUS_RC="0")
assert "Unavailable" in check(tailscale, ["--status"], 1, STATUS_RC="1")

stub("claude", """
if [ "$2" = login ]; then touch "$HOME/login"; exit 0; fi
echo "$CLAUDE_STATUS"
exit "$STATUS_RC" """)
ai = wrapper("ai", "claude")
signed_in = '{"loggedIn":true,"authMethod":"fixture"}'
check(ai, ["--claude", "--status"], 0, STATUS_RC="0", CLAUDE_STATUS=signed_in)
check(ai, ["--claude"], 0, STATUS_RC="0", CLAUDE_STATUS=signed_in)
assert not (home / "login").exists()
for rc, payload in [("1", signed_in), ("0", '{"loggedIn":"true"}')]:
    check(ai, ["--claude", "--status"], 1, STATUS_RC=rc, CLAUDE_STATUS=payload)
    assert not (home / "login").exists()
    check(ai, ["--claude"], 1, STATUS_RC=rc, CLAUDE_STATUS=payload)
    (home / "login").unlink()

stub("ssh-add", 'echo "$EXPECTED_SIGNING_KEY"; exit "$SSH_RC"')
stub("op", """
if [ -n "${OP_PAYLOAD:-}" ]; then
  printf '%s\\n' "$OP_PAYLOAD"
else
  echo '[{"shorthand":"fixture"}]'
fi
exit "$OP_RC" """)
onepassword = wrapper("onepassword", "openssh")
assert "account list reachable" in check(onepassword, ["--status"], 0, SSH_RC="0", OP_RC="0")
assert "unknown" in check(onepassword, ["--status"], 1, SSH_RC="1", OP_RC="0")
assert "not connected" in check(onepassword, ["--status"], 1, SSH_RC="0", OP_RC="1")
for bad_op in ("[null]", "[{}]"):
    assert "not connected" in check(
        onepassword, ["--status"], 1, SSH_RC="0", OP_RC="0", OP_PAYLOAD=bad_op
    )

stub("fprintd-list", """
if [ -n "${FPRINT_LIST_OUT:-}" ]; then
  printf '%s\\n' "$FPRINT_LIST_OUT"
  exit 0
fi
test -f "$HOME/enrolled" || exit 1
echo "- #0: right-index-finger" """)
stub("fprintd-enroll", 'touch "$HOME/enrolled"')
fingerprint = wrapper("fingerprint", "fprintd")
check(fingerprint, [], 1)
assert not (home / "enrolled").exists()
check(fingerprint, ["--status"], 1, FPRINT_LIST_OUT="- unexpected")
check(fingerprint, ["--status"], 0, FPRINT_LIST_OUT="- #0: right-index-finger")
check(fingerprint, ["--force"], 1, FPRINT_LIST_OUT="- #0: left-index-finger")
(home / "enrolled").unlink()
check(fingerprint, ["--force"], 0)
assert (home / "enrolled").exists()

stub("flatpak", """
case "$1" in
  remotes) echo "$REMOTE"; exit "$REMOTE_RC" ;;
  info) exit "$INFO_RC" ;;
  *) exit 99 ;;
esac""")
sober = wrapper("sober", "flatpak", host="NEUMANN_BIN")
check(sober, ["--status"], 0, REMOTE="flathub", REMOTE_RC="0", INFO_RC="0")
check(sober, ["--status"], 1, REMOTE="flathub", REMOTE_RC="0", INFO_RC="1")
assert "missing" in check(sober, ["--status"], 1, REMOTE="other", REMOTE_RC="0", INFO_RC="0")
assert "unobservable" in check(sober, ["--status"], 1, REMOTE="flathub", REMOTE_RC="1", INFO_RC="0")

# Exercise built Orion host-setup wrappers (onepassword, t3-pair).
orion_work.mkdir(parents=True)
orion_enrolled = orion_work / "op-enrolled"

stub("id", 'echo "${UID_STUB:-1000}"')
stub("t3", """
if [ -n "${T3_UMASK_FILE:-}" ]; then
  umask > "$T3_UMASK_FILE"
fi
if [ "$1 $2" = "connect status" ]; then exit 19; fi
exit 0""")
stub("systemctl", "exit 0")
stub("op", """
case "$1 $2" in
  "account add") touch "$ORION_ENROLLED" ;;
  "account list")
    if [ -f "$ORION_ENROLLED" ]; then
      printf '[{"shorthand":"%s"}]\\n' "$SHORTHAND"
    else
      echo '[]'
    fi ;;
  *) exit 99 ;;
esac""")

def run_orion(exe, args, expected, **flags):
    env = {
        **os.environ,
        "HOME": str(orion_work),
        "ORION_ENROLLED": str(orion_enrolled),
        **flags,
    }
    result = subprocess.run([exe, *args], input="", env=env, text=True, capture_output=True, timeout=10)
    assert result.returncode == expected, (exe, args, flags, result)
    return result

orion_op = wrapper("onepassword", "_1password-cli", host="ORION_BIN")
run_orion(orion_op, [], 1, SHORTHAND="other")
orion_enrolled.unlink()
run_orion(orion_op, [], 0, SHORTHAND="my")

orion_tailscale = wrapper("tailscale", "tailscale", host="ORION_BIN")
ts_log = orion_work / "tailscale.log"
ts_flag = orion_work / "tailscale-enrolled"
run_orion(
    orion_tailscale,
    [],
    7,
    PATH=f"{stubs}:{os.environ['PATH']}",
    TAILSCALE_LOG=str(ts_log),
    TAILSCALE_ENROLLED_FLAG=str(ts_flag),
    SET_RC="7",
)
ts_mutations = [line for line in ts_log.read_text().splitlines() if not line.startswith("status ")]
assert ts_mutations == [
    "up --qr",
    "set --advertise-exit-node",
], ts_mutations
ts_log.unlink()
run_orion(
    orion_tailscale,
    [],
    0,
    PATH=f"{stubs}:{os.environ['PATH']}",
    TAILSCALE_LOG=str(ts_log),
    TAILSCALE_ENROLLED_FLAG=str(ts_flag),
    SET_RC="0",
)
ts_retry_mutations = [line for line in ts_log.read_text().splitlines() if not line.startswith("status ")]
assert ts_retry_mutations == [
    "set --advertise-exit-node",
], ts_retry_mutations

orion_pair = wrapper("t3-pair", "systemd", "t3", host="ORION_BIN")
orion_pair.write_text(orion_pair.read_text().replace('export PATH="', f'export PATH="{stubs}:', 1))
pair_umask_file = orion_work / "pair-umask"
run_orion(orion_pair, ["--status"], 19, T3_UMASK_FILE=str(pair_umask_file))
assert pair_umask_file.read_text().strip() == "0077", pair_umask_file.read_text()
pair_umask_file.unlink()
root_pair = run_orion(orion_pair, ["--status"], 1, UID_STUB="0", T3_UMASK_FILE=str(pair_umask_file))
assert "without sudo" in root_pair.stderr, root_pair.stderr
assert not pair_umask_file.exists(), "t3 should not run when host-setup-t3-pair --status is invoked as root"
PY
}

test_grok_bot() {
  local grok_ws="$PWD/grok-torvalds"
  mkdir -p "$grok_ws/config/Grok Bot" "$grok_ws/home/.grokbot"
  expect_exit 1 "torvalds: host-setup-grok-bot --status (empty)" \
    env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status
  printf '{"signedIn":true}\n' > "$grok_ws/config/Grok Bot/desktop-status.json"
  # Absent settings.json defaults to off and passes when signed in.
  HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status >/dev/null
  printf '{"egressTunnelEnabled":false}\n' > "$grok_ws/home/.grokbot/settings.json"
  HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status >/dev/null
  printf '{"egressTunnelEnabled":true}\n' > "$grok_ws/home/.grokbot/settings.json"
  expect_exit 1 "torvalds: host-setup-grok-bot --status (egressTunnelEnabled=true)" \
    env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status
  printf '{"egressTunnelEnabled":"false"}\n' > "$grok_ws/home/.grokbot/settings.json"
  expect_exit 1 "Grok Bot routing must be boolean" \
    env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status

  printf '{"activeAccountScope":"fixture","egressTunnelEnabled":false}\n' > "$grok_ws/home/.grokbot/settings.json"
  printf '{}\n' > "$grok_ws/config/Grok Bot/sand-secrets.json"
  printf '{}\n' > "$grok_ws/config/Grok Bot/desktop-status.json"
  expect_exit 1 "Grok Bot fallback rejects empty sand-secrets.json" \
    env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status
  printf '{"token":"fixture"}\n' > "$grok_ws/config/Grok Bot/sand-secrets.json"
  local fallback_out=""
  fallback_out="$(HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status)"
  grep -Fq -- 'Grok Bot login:   local account markers present' <<<"$fallback_out"
  for primary in false null '"true"'; do
    printf '{"signedIn":%s}\n' "$primary" > "$grok_ws/config/Grok Bot/desktop-status.json"
    expect_exit 1 "Grok Bot fallback cannot override signedIn=$primary" \
      env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status
  done
  printf '{"signedIn":true}\n' > "$grok_ws/config/Grok Bot/desktop-status.json"
  # Existing but malformed settings.json must fail closed under policy=off.
  printf '{invalid json\n' > "$grok_ws/home/.grokbot/settings.json"
  expect_exit 1 "torvalds: host-setup-grok-bot --status (malformed settings.json)" \
    env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status
  rm -rf "$grok_ws"

  local grok_orion="$PWD/grok-orion"
  mkdir -p "$grok_orion/config/Grok Bot" "$grok_orion/home/.grokbot"
  printf '{"signedIn":true}\n' > "$grok_orion/config/Grok Bot/desktop-status.json"
  printf '{"egressTunnelEnabled":false}\n' > "$grok_orion/home/.grokbot/settings.json"
  HOME="$grok_orion/home" XDG_CONFIG_HOME="$grok_orion/config" "$ORION_BIN/host-setup-grok-bot" --status >/dev/null
  printf '{"egressTunnelEnabled":true}\n' > "$grok_orion/home/.grokbot/settings.json"
  HOME="$grok_orion/home" XDG_CONFIG_HOME="$grok_orion/config" "$ORION_BIN/host-setup-grok-bot" --status >/dev/null
  rm -rf "$grok_orion"
}

test_gui_apps() {
  local gui_home="$PWD/gui-torvalds"
  mkdir -p "$gui_home/home" "$gui_home/config" "$gui_home/data"
  expect_exit 1 "torvalds: host-setup-gui-apps --status (empty)" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status
  mkdir -p \
    "$gui_home/config/t3code-v2" \
    "$gui_home/config/zen" \
    "$gui_home/config/obsidian" \
    "$gui_home/data/remmina" \
    "$gui_home/config/vesktop/settings"
  touch "$gui_home/config/vesktop/settings.json" "$gui_home/config/vesktop/settings/settings.json"
  expect_exit 1 "torvalds: host-setup-gui-apps --status (missing fastmail)" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status
  mkdir -p "$gui_home/config/Fastmail"
  local status_out=""
  status_out="$(HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status)"
  # Activation-seeded $XDG_DATA_HOME/remmina must not mark ritchie initialized.
  grep -qE 'ritchie[[:space:]]+\[OPTIONAL\]' <<<"$status_out"
  grep -qE 'vesktop[[:space:]]+\[OPTIONAL\]' <<<"$status_out"
  touch "$gui_home/config/vesktop/state.json"
  status_out="$(HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status)"
  grep -qE 'vesktop[[:space:]]+\[INIT\]' <<<"$status_out"
  grep -qE 'ritchie[[:space:]]+\[OPTIONAL\]' <<<"$status_out"
  mkdir -p "$gui_home/config/remmina"
  : > "$gui_home/config/remmina/remmina.pref"
  status_out="$(HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status)"
  grep -qE 'ritchie[[:space:]]+\[INIT\]' <<<"$status_out"
  grep -qE 'vesktop[[:space:]]+\[INIT\]' <<<"$status_out"
  HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" WAYLAND_DISPLAY="" DISPLAY="" PATH="$TORVALDS_BIN" \
    host-setup-gui-apps zen >/dev/null
  expect_exit 2 "torvalds: host-setup-gui-apps sober (non-neumann)" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$TORVALDS_BIN" host-setup-gui-apps sober
  HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" WAYLAND_DISPLAY="" DISPLAY="" PATH="$NEUMANN_BIN" \
    "$NEUMANN_BIN/host-setup-gui-apps" sober >/dev/null
  expect_exit 2 "torvalds: host-setup-gui-apps unknown" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$TORVALDS_BIN" host-setup-gui-apps unknown
  expect_exit 2 "torvalds: host-setup-gui-apps empty app name" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$TORVALDS_BIN" host-setup-gui-apps ""
  expect_exit 2 "torvalds: host-setup-gui-apps bracket app name" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$TORVALDS_BIN" host-setup-gui-apps 'foo]'
  rm -rf "$gui_home"
}

main() {
  test_dispatcher
  test_cli_flags
  test_ai_and_gh
  test_onepassword_agent
  test_status_probes
  test_grok_bot
  test_gui_apps
}

main "$@"
