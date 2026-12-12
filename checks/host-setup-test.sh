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

  HOME="$home_dir" PATH="$TORVALDS_BIN" "$FIRST_CMD" --help >/dev/null
  HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup "$FIRST_CMD" --help >/dev/null
  HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup help "$FIRST_SHORT" >/dev/null
  help_flag_out="$(HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup help --help)"
  test "$help_flag_out" = "$help_out"

  if HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup nonexistent-command >/dev/null 2>&1; then
    echo "host-setup accepted nonexistent-command" >&2
    exit 1
  fi

  expect_exit 2 "host-setup status --bogus" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup status --bogus

  # Test aggregate `host-setup status` / `host-setup --status` with isolated stubs.
  local status_stub_dir="$PWD/status-stubs"
  mkdir -p "$status_stub_dir"
  printf '#!%s\n# host-setup: Alpha stub\n[ "$1" = "--status" ] && echo "alpha ok"\nexit 0\n' \
    "$RUNTIME_SHELL" > "$status_stub_dir/host-setup-alpha"
  printf '#!%s\n# host-setup: Beta stub\n[ "$1" = "--status" ] && echo "beta ok"\nexit 0\n' \
    "$RUNTIME_SHELL" > "$status_stub_dir/host-setup-beta"
  chmod +x "$status_stub_dir/host-setup-alpha" "$status_stub_dir/host-setup-beta"

  local status_ok_out status_flag_out status_fail_out
  status_ok_out="$(HOME="$home_dir" PATH="$status_stub_dir" "$TORVALDS_BIN/host-setup" status)"
  status_flag_out="$(HOME="$home_dir" PATH="$status_stub_dir" "$TORVALDS_BIN/host-setup" --status)"
  test "$status_ok_out" = "$status_flag_out"
  grep -Fq -- '[PASS] host-setup-alpha' <<<"$status_ok_out"
  grep -Fq -- '[PASS] host-setup-beta' <<<"$status_ok_out"

  printf '#!%s\n# host-setup: Alpha failing stub\n[ "$1" = "--status" ] && echo "alpha missing"\nexit 1\n' \
    "$RUNTIME_SHELL" > "$status_stub_dir/host-setup-alpha"
  chmod +x "$status_stub_dir/host-setup-alpha"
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
  expect_exit 2 "torvalds: host-setup-gh --status --" \
    env HOME="$home_dir" PATH="$TORVALDS_BIN" host-setup-gh --status --
  expect_exit 2 "orion: host-setup-onepassword --bogus-flag" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-onepassword" --bogus-flag
  expect_exit 2 "orion: host-setup-onepassword --status --force" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-onepassword" --status --force
  expect_exit 2 "orion: host-setup-t3-pair --ttl 5m --status" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-t3-pair" --ttl 5m --status
  expect_exit 2 "orion: host-setup-obsidian-sync --status --force" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-obsidian-sync" --status --force
  expect_exit 2 "orion: host-setup-obsidian-sync --vault (empty)" \
    env HOME="$home_dir" PATH="$ORION_BIN" "$ORION_BIN/host-setup-obsidian-sync" --vault ""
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

  printf '#!%s\nexit 1\n' "$RUNTIME_SHELL" > "$agy_home/bin/agy-unauth"
  chmod +x "$agy_home/bin/agy-unauth"
  expect_exit 1 "torvalds: host-setup-ai --agy --status (unauthenticated)" \
    env HOME="$agy_home/home" PATH="$TORVALDS_BIN" ANTIGRAVITY_BIN="$agy_home/bin/agy-unauth" \
    host-setup-ai --agy --status
  printf '#!%s\n[ "$1" = "usage" ] && exit 0\nexit 1\n' \
    "$RUNTIME_SHELL" > "$agy_home/bin/agy"
  chmod +x "$agy_home/bin/agy"
  mkdir -p "$agy_home/home/.t3/userdata/providers/antigravity/inst1/antigravity-acp"
  printf 'tok\n' > "$agy_home/home/.t3/userdata/providers/antigravity/inst1/antigravity-acp/antigravity-oauth-token"
  HOME="$agy_home/home" PATH="$TORVALDS_BIN" ANTIGRAVITY_BIN="$agy_home/bin/agy" \
    host-setup-ai --agy --status >/dev/null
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
  expect_exit 1 "torvalds: host-setup-onepassword --status (empty HOME)" \
    env HOME="$op_ws/empty-home" PATH="$TORVALDS_BIN" host-setup-onepassword --status

  run_onepassword_agent_case "$op_ws" "exact" "exact" 0 'JJ signing key:   exposed'
  run_onepassword_agent_case "$op_ws" "mismatch" "mismatch" 1 'JJ signing key:   not exposed by 1Password agent'
  rm -rf "$op_ws"
}

test_status_probes() {
  python3 - "$PWD/status-probes" <<'PY'
import os
from pathlib import Path
import re
import shlex
import socket
import subprocess
import sys

work = Path(sys.argv[1])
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

def wrapper(name):
    host = "NEUMANN_BIN" if name == "sober" else "TORVALDS_BIN"
    source = (Path(os.environ[host]) / f"host-setup-{name}").read_text()
    assert 'export PATH="' in source
    source = source.replace('export PATH="', f'export PATH="{stubs}:', 1)
    if name == "ai":
        source, count = re.subn(r"^(?:export )?CLAUDE_BIN=.*$", f"CLAUDE_BIN={shlex.quote(str(stubs / 'claude'))}", source, flags=re.M)
        assert count == 1
    path = work / name
    path.write_text(source)
    path.chmod(0o700)
    return path

def check(exe, args, expected, **flags):
    result = subprocess.run([exe, *args], env={**os.environ, "HOME": str(home), **flags},
                            text=True, capture_output=True, timeout=10)
    assert result.returncode == expected, (exe, args, flags, result)
    return result.stdout

stub("tailscale", """echo '{"BackendState":"Running","Self":{"HostName":"torvalds"}}'
exit "$STATUS_RC" """)
tailscale = wrapper("tailscale")
check(tailscale, ["--status"], 0, STATUS_RC="0")
assert "Unavailable" in check(tailscale, ["--status"], 1, STATUS_RC="1")

stub("claude", """
if [ "$2" = login ]; then touch "$HOME/login"; exit 0; fi
echo "$CLAUDE_STATUS"
exit "$STATUS_RC" """)
ai = wrapper("ai")
signed_in = '{"loggedIn":true,"authMethod":"fixture"}'
check(ai, ["--claude", "--status"], 0, STATUS_RC="0", CLAUDE_STATUS=signed_in)
check(ai, ["--claude"], 0, STATUS_RC="0", CLAUDE_STATUS=signed_in)
assert not (home / "login").exists()
for rc, payload in [("1", signed_in), ("0", '{"loggedIn":"true"}')]:
    check(ai, ["--claude", "--status"], 1, STATUS_RC=rc, CLAUDE_STATUS=payload)
    check(ai, ["--claude"], 1, STATUS_RC=rc, CLAUDE_STATUS=payload)
    (home / "login").unlink()

stub("ssh-add", 'echo "$EXPECTED_SIGNING_KEY"; exit "$SSH_RC"')
stub("op", """echo '[{"shorthand":"fixture"}]'; exit "$OP_RC" """)
onepassword = wrapper("onepassword")
check(onepassword, ["--status"], 0, SSH_RC="0", OP_RC="0")
assert "unknown" in check(onepassword, ["--status"], 1, SSH_RC="1", OP_RC="0")
assert "not connected" in check(onepassword, ["--status"], 1, SSH_RC="0", OP_RC="1")

stub("fprintd-list", 'test -f "$HOME/enrolled" || exit 1; echo "- #0: right-index-finger"')
stub("fprintd-enroll", 'touch "$HOME/enrolled"')
fingerprint = wrapper("fingerprint")
check(fingerprint, [], 1)
assert not (home / "enrolled").exists()
check(fingerprint, ["--force"], 0)
assert (home / "enrolled").exists()

stub("flatpak", """
case "$1" in
  remotes) echo "$REMOTE"; exit "$REMOTE_RC" ;;
  info) exit "$INFO_RC" ;;
  *) exit 99 ;;
esac""")
sober = wrapper("sober")
check(sober, ["--status"], 0, REMOTE="flathub", REMOTE_RC="0", INFO_RC="0")
check(sober, ["--status"], 1, REMOTE="flathub", REMOTE_RC="0", INFO_RC="1")
assert "missing" in check(sober, ["--status"], 1, REMOTE="other", REMOTE_RC="0", INFO_RC="0")
assert "unobservable" in check(sober, ["--status"], 1, REMOTE="flathub", REMOTE_RC="1", INFO_RC="0")

# Exercise built Orion host-setup wrappers (obsidian-sync, onepassword, t3-pair).
orion_work = work / "orion"
orion_stubs = orion_work / "bin"
orion_stubs.mkdir(parents=True)
orion_calls = orion_work / "calls"
orion_auth = orion_work / "auth-token"
orion_auth.write_text("fixture\n")
orion_enrolled = orion_work / "op-enrolled"

def orion_stub(name, script):
    path = orion_stubs / name
    path.write_text(f"#!{os.environ['RUNTIME_SHELL']}\n{script}\n")
    path.chmod(0o700)
    return path

ob_stub = orion_stub("ob", """
echo "$1" >> "$ORION_CALLS"
case "$1" in
  sync-status) exit "$STATUS_RC" ;;
  sync-list-remote|sync-setup) exit 0 ;;
  *) exit 99 ;;
esac""")
t3_stub = orion_stub("t3", 'if [ "$1 $2" = "connect status" ]; then exit 19; fi; exit 0')
orion_stub("systemctl", """
echo "$2" >> "$ORION_CALLS"
if [ "$2" = "$FAIL_STEP" ]; then exit 17; fi
exit 0""")
orion_stub("op", """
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

def orion_wrapper(name, env_overrides):
    source = (Path(os.environ["ORION_BIN"]) / f"host-setup-{name}").read_text()
    assert 'export PATH="' in source
    source = source.replace('export PATH="', f'export PATH="{orion_stubs}:', 1)
    for key, val in env_overrides.items():
        source, count = re.subn(rf"^(?:export )?{key}=.*$", f"export {key}={shlex.quote(str(val))}", source, flags=re.M)
        assert count == 1, (name, key, count)
    path = orion_work / f"host-setup-{name}"
    path.write_text(source)
    path.chmod(0o700)
    return path

def run_orion(exe, args, expected, stdin_text="", **flags):
    env = {
        **os.environ,
        "HOME": str(orion_work),
        "ORION_CALLS": str(orion_calls),
        "ORION_ENROLLED": str(orion_enrolled),
        "FAIL_STEP": "none",
        **flags,
    }
    result = subprocess.run([exe, *args], input=stdin_text, env=env, text=True, capture_output=True, timeout=10)
    assert result.returncode == expected, (exe, args, flags, result)
    return result

obs_sync = orion_wrapper("obsidian-sync", {
    "HOME_DIR": orion_work,
    "OB_BIN": ob_stub,
    "AUTH_TOKEN": orion_auth,
    "VAULT_PATH": orion_work / "vault",
})
for err_rc in ("1", "2", "70"):
    orion_calls.write_text("")
    run_orion(obs_sync, [], int(err_rc), STATUS_RC=err_rc)
    assert orion_calls.read_text().splitlines() == ["sync-status"]

orion_calls.write_text("")
run_orion(obs_sync, [], 0, stdin_text="remote\n", STATUS_RC="3")
assert "sync-setup" in orion_calls.read_text().splitlines()

for step in ("cat", "reset-failed", "restart", "status"):
    orion_calls.write_text("")
    run_orion(obs_sync, [], 17, STATUS_RC="0", FAIL_STEP=step)
    assert "sync-setup" not in orion_calls.read_text().splitlines()

orion_op = orion_wrapper("onepassword", {})
run_orion(orion_op, [], 1, SHORTHAND="other")
assert orion_enrolled.exists()
orion_enrolled.unlink()
run_orion(orion_op, [], 0, SHORTHAND="my")

orion_pair = orion_wrapper("t3-pair", {"T3_BIN": t3_stub, "T3_STATE": orion_work / "t3"})
run_orion(orion_pair, ["--status"], 19)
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
  HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" PATH="$TORVALDS_BIN" host-setup-grok-bot --status >/dev/null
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
  mkdir -p "$gui_home/home" "$gui_home/config" "$gui_home/data" "$gui_home/bin"
  expect_exit 1 "torvalds: host-setup-gui-apps --status (empty)" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status
  mkdir -p \
    "$gui_home/config/t3code-v2" \
    "$gui_home/config/zen" \
    "$gui_home/config/obsidian" \
    "$gui_home/data/remmina" \
    "$gui_home/config/vesktop/settings"
  touch "$gui_home/config/vesktop/settings.json" "$gui_home/config/vesktop/settings/settings.json"
  local status_out=""
  status_out="$(HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status)"
  # Activation-seeded $XDG_DATA_HOME/remmina must not mark ritchie initialized.
  grep -qE 'ritchie[[:space:]]+\[OPTIONAL\]' <<<"$status_out"
  grep -qE 'vesktop[[:space:]]+\[OPTIONAL\]' <<<"$status_out"
  touch "$gui_home/config/vesktop/state.json"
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
  expect_exit 2 "torvalds: host-setup-gui-apps bogus-app" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$TORVALDS_BIN" host-setup-gui-apps bogus-app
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
