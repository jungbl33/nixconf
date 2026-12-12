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
  # Verify DEFAULT_ANTIGRAVITY_BIN is embedded and points to an executable store binary.
  local default_agy=""
  default_agy="$(grep -m1 -E '^(export )?DEFAULT_ANTIGRAVITY_BIN=' "$TORVALDS_BIN/host-setup-ai" | cut -d= -f2- | tr -d "'\"")"
  test -n "$default_agy"
  test -x "$default_agy"

  local agy_home="$PWD/agy-torvalds"
  mkdir -p "$agy_home/home" "$agy_home/bin"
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
  local op_ws="$1" case_name="$2" mode="$3" expected_rc="$4" check_exposed="$5"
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
    if [ "$check_exposed" = "true" ]; then
      grep -Fq -- 'JJ signing key:   exposed' <<<"$status_out"
    else
      grep -Fq -- 'JJ signing key:   not exposed by 1Password agent' <<<"$status_out"
    fi
  )
}

test_onepassword_agent() {
  local op_ws="$PWD/onepassword-torvalds"
  mkdir -p "$op_ws/empty-home"
  expect_exit 1 "torvalds: host-setup-onepassword --status (empty HOME)" \
    env HOME="$op_ws/empty-home" PATH="$TORVALDS_BIN" host-setup-onepassword --status

  run_onepassword_agent_case "$op_ws" "exact" "exact" 0 "true"
  run_onepassword_agent_case "$op_ws" "mismatch" "mismatch" 1 "false"
  rm -rf "$op_ws"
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
    "$gui_home/data/remmina"
  local status_out=""
  status_out="$(HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status)"
  # Activation-seeded $XDG_DATA_HOME/remmina must not mark ritchie initialized.
  grep -qE 'ritchie[[:space:]]+\[OPTIONAL\]' <<<"$status_out"
  mkdir -p "$gui_home/config/remmina"
  : > "$gui_home/config/remmina/remmina.pref"
  status_out="$(HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" XDG_DATA_HOME="$gui_home/data" PATH="$TORVALDS_BIN" host-setup-gui-apps --status)"
  grep -qE 'ritchie[[:space:]]+\[INIT\]' <<<"$status_out"

  HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" WAYLAND_DISPLAY="" DISPLAY="" PATH="$TORVALDS_BIN" \
    host-setup-gui-apps zen >/dev/null
  expect_exit 2 "torvalds: host-setup-gui-apps sober (non-neumann)" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$TORVALDS_BIN" host-setup-gui-apps sober
  HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" WAYLAND_DISPLAY="" DISPLAY="" PATH="$NEUMANN_BIN" \
    "$NEUMANN_BIN/host-setup-gui-apps" sober >/dev/null
  expect_exit 2 "torvalds: host-setup-gui-apps bogus-app" \
    env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$TORVALDS_BIN" host-setup-gui-apps bogus-app
  rm -rf "$gui_home"
}

main() {
  test_dispatcher
  test_cli_flags
  test_ai_and_gh
  test_onepassword_agent
  test_grok_bot
  test_gui_apps
}

main "$@"
