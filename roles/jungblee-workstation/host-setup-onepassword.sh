# host-setup: Configure and verify 1Password desktop, CLI, and SSH agent
usage() {
  cat <<'EOF'
Usage: host-setup-onepassword [--status] [--force]

Verify or guide GUI setup for 1Password desktop integration on workstations
(CLI app integration + SSH agent exposing the declared Jujutsu signing key).

Options:
  --status    Check ~/.1password/agent.sock, JJ signing key via ssh-add -L, and op CLI
  --force     Launch/guide GUI setup steps even when already verified
  -h, --help  Show this help and GUI checklist

One-time desktop settings:
  1. Open and unlock 1Password desktop.
  2. Settings -> Security: enable "Unlock using system authentication".
  3. Settings -> Developer: enable "Integrate with 1Password CLI" and "Use the SSH Agent".
  4. Keep system tray enabled, but keep "Start at login" OFF (Niri launches it).
EOF
}

mode="setup"
force=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --status)
      mode="status"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    *)
      printf 'host-setup-onepassword: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && "$force" == "true" ]]; then
  printf 'host-setup-onepassword: --status cannot be combined with --force\n' >&2
  exit 2
fi

expected_key_type=""
expected_key_blob=""
read -r expected_key_type expected_key_blob _ <<<"$EXPECTED_SIGNING_KEY" || true

agent_has_signing_key() {
  local keys="$1"
  local key_type="" key_blob=""
  while read -r key_type key_blob _; do
    if [[ -n "$expected_key_type" && -n "$expected_key_blob" && "$key_type" == "$expected_key_type" && "$key_blob" == "$expected_key_blob" ]]; then
      return 0
    fi
  done <<<"$keys"
  return 1
}

check_status() {
  local ok=0
  local agent_socket="${HOME}/.1password/agent.sock"

  if [[ -S "$agent_socket" ]]; then
    local keys=""
    printf 'SSH agent socket: present (%s)\n' "$agent_socket"
    if ! keys="$(SSH_AUTH_SOCK="$agent_socket" timeout 5 ssh-add -L </dev/null 2>/dev/null)"; then
      printf 'JJ signing key:   unknown (agent query failed or timed out)\n'
      ok=1
    elif agent_has_signing_key "$keys"; then
      printf 'JJ signing key:   exposed\n'
    else
      printf 'JJ signing key:   not exposed by 1Password agent\n'
      ok=1
    fi
  else
    printf 'SSH agent socket: missing (%s)\n' "$agent_socket"
    printf 'JJ signing key:   unknown (agent socket unavailable)\n'
    ok=1
  fi

  if [[ "${SSH_AUTH_SOCK:-}" != "$agent_socket" ]]; then
    printf 'Note: current shell SSH_AUTH_SOCK=%s (expected %s inside local Niri sessions)\n' \
      "${SSH_AUTH_SOCK:-unset}" "$agent_socket"
  fi

  local accounts_json=""
  local account_count=0
  if command -v op >/dev/null 2>&1; then
    if accounts_json="$(timeout 5 op account list --format=json </dev/null 2>/dev/null)" \
      && account_count="$(jq -es '
        select(length == 1 and (.[0] | type == "array"))
        | .[0]
        | select(all(type == "object" and (
            ((.shorthand? // "") | type == "string" and length > 0)
            or ((.url? // "") | type == "string" and length > 0)
            or ((.email? // "") | type == "string" and length > 0)
          )))
        | length
      ' 2>/dev/null <<<"$accounts_json")" \
      && [[ "$account_count" -gt 0 ]]; then
      printf '1Password CLI:    account list reachable (%s account(s); interactive approval requires desktop unlock)\n' "$account_count"
      jq -r '.[] | "  - \(.shorthand // "-") (\(.url // "-"), \(.email // "-"))"' <<<"$accounts_json"
    else
      printf '1Password CLI:    not connected or locked\n'
      ok=1
    fi
  else
    printf '1Password CLI:    op binary missing from PATH (expected setgid /run/wrappers/bin/op)\n'
    ok=1
  fi

  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  rc=0
  check_status || rc=$?
  exit "$rc"
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-onepassword: run as %s without sudo.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$force" == "false" ]] && check_status; then
  printf '\n1Password SSH agent and CLI account list are active (verify desktop approval interactively).\n'
  exit 0
fi

printf '\n'
if [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
  if ! pgrep -u "$(id -u)" -x 1password >/dev/null 2>&1; then
    printf 'Launching 1Password desktop...\n'
    nohup "$ONEPASSWORD_GUI" </dev/null >/dev/null 2>&1 &
  fi
else
  printf 'No graphical display detected; apply these settings inside a Niri session on %s:\n' "$(uname -n)"
fi

cat <<'EOF'
Complete these 1Password desktop settings:
  1. Unlock 1Password.
  2. Settings -> Security: enable "Unlock using system authentication".
  3. Settings -> Developer: enable "Integrate with 1Password CLI" and "Use the SSH Agent".
  4. Keep "Start at login" disabled (Niri owns startup).
EOF

if [[ -t 0 ]]; then
  printf '\n'
  read -r -p 'Press Enter after applying these settings to re-check status... ' _ || true
  printf '\n'
  rc=0
  check_status || rc=$?
  exit "$rc"
fi

exit 1
