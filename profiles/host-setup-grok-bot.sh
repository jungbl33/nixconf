# host-setup: Configure and verify Grok Bot login and routing policy
case "$ROUTING_POLICY" in
  off|optional-on) ;;
  *)
    printf 'host-setup-grok-bot: unsupported ROUTING_POLICY: %s\n' "$ROUTING_POLICY" >&2
    exit 2
    ;;
esac

usage() {
  cat <<EOF
Usage: host-setup-grok-bot [--status] [--force]

Verify or guide Grok Bot browser sign-in and host routing policy
(configured routing policy on $(uname -n): $ROUTING_POLICY).

Options:
  --status    Check Grok Bot sign-in state and egressTunnelEnabled setting
  --force     Launch/guide setup steps even if already signed in
  -h, --help  Show this help and post-login guidance

Policy:
  - Workstations (routing=off): keep "Route traffic through this computer" OFF.
  - Orion (routing=optional-on): optionally enable routing in Settings -> Computer -> Your computer.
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
      printf 'host-setup-grok-bot: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && "$force" == "true" ]]; then
  printf 'host-setup-grok-bot: --status cannot be combined with --force\n' >&2
  exit 2
fi

config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/Grok Bot"
data_dir="$HOME/.grokbot"
status_file="$config_dir/desktop-status.json"
settings_file="$data_dir/settings.json"
secrets_file="$config_dir/sand-secrets.json"

check_status() {
  local signed_in=absent
  if [[ -e "$status_file" || -L "$status_file" ]]; then
    signed_in="$(jq -ers '
      select(length == 1) | .[0] | objects
      | if has("signedIn") then (.signedIn == true | tostring) else "absent" end
    ' "$status_file" 2>/dev/null)" || signed_in=false
  fi

  local egress_state="false (default; settings.json absent)"
  if [[ -e "$settings_file" || -L "$settings_file" ]]; then
    local settings=""
    if settings="$(jq -ces 'select(length == 1) | .[0] | objects' "$settings_file" 2>/dev/null)"; then
      if [[ "$signed_in" == absent && -f "$secrets_file" && -s "$secrets_file" ]] \
        && jq -es 'length == 1 and (.[0] | type == "object" and length > 0)' "$secrets_file" >/dev/null 2>&1 \
        && jq -e '.activeAccountScope | type == "string" and length > 0' >/dev/null <<<"$settings"; then
        signed_in=fallback
      fi
      egress_state="$(jq -r '
        if (has("egressTunnelEnabled") | not) or .egressTunnelEnabled == false then "false"
        elif .egressTunnelEnabled == true then "true"
        else "invalid" end
      ' <<<"$settings")"
    else
      egress_state="invalid"
    fi
  fi

  if [[ "$signed_in" == "true" ]]; then
    printf 'Grok Bot login:   signed in\n'
  elif [[ "$signed_in" == "fallback" ]]; then
    printf 'Grok Bot login:   local account markers present (desktop-status.json lacks signedIn)\n'
  else
    printf 'Grok Bot login:   not signed in\n'
  fi
  printf 'Traffic routing:  %s (egressTunnelEnabled, policy: %s)\n' "$egress_state" "$ROUTING_POLICY"

  if [[ "$signed_in" != "true" && "$signed_in" != "fallback" ]]; then
    return 1
  fi
  if [[ "$egress_state" == "invalid" ]]; then
    printf 'Warning: cannot verify a boolean egressTunnelEnabled setting in %s.\n' "$settings_file" >&2
    return 1
  fi
  if [[ "$ROUTING_POLICY" == "off" && "$egress_state" == "true" ]]; then
    printf 'Warning: workstation Grok Bot routing must remain OFF (Settings -> Computer -> Your computer).\n'
    return 1
  fi
  return 0
}

if [[ "$mode" == "status" ]]; then
  rc=0
  check_status || rc=$?
  exit "$rc"
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-grok-bot: run as %s without sudo.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$force" == "false" ]] && check_status; then
  printf '\nGrok Bot is already configured.\n'
  exit 0
fi

grok_bot_running() {
  local pid="" args=""
  while read -r pid args; do
    [[ "$pid" == "$$" || "$args" == *host-setup-* ]] && continue
    if [[ "$args" =~ (/|\.)grok-bot(-wrapped)?([[:space:]]|$)|/grok-bot/ ]]; then
      return 0
    fi
  done < <(ps -u "$(id -u)" -o pid=,args= 2>/dev/null || true)
  return 1
}

printf '\n'
if [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
  if ! grok_bot_running; then
    printf 'Launching Grok Bot...\n'
    nohup "$GROK_BOT_BIN" </dev/null >/dev/null 2>&1 &
  fi
else
  printf 'No graphical display detected; open Grok Bot inside your desktop session on %s.\n' "$(uname -n)"
fi

if [[ "$ROUTING_POLICY" == "off" ]]; then
  cat <<'EOF'
Complete Grok Bot setup:
  1. Finish browser authentication and return to Grok Bot.
  2. Keep Settings -> Computer -> Your computer -> "Route traffic through this computer" OFF.
EOF
else
  cat <<'EOF'
Complete Grok Bot setup on Orion:
  1. Finish browser authentication via Orion Chrome and return to Grok Bot.
  2. Optionally enable Settings -> Computer -> Your computer -> "Route traffic through this computer".
EOF
fi

if [[ -t 0 ]]; then
  printf '\n'
  read -r -p 'Press Enter after completing login/settings to re-check status... ' _ || true
  printf '\n'
  rc=0
  check_status || rc=$?
  exit "$rc"
fi

exit 1
