# host-setup: Initialize Orion Aven sync server, join Orion client sync, or check MCP/tunnel status
usage() {
  cat <<EOF
Usage: host-setup-aven [--status] [--join] [--force]

Initialize Orion's encrypted Aven sync server (https://$SYNC_DOMAIN) as jungblee,
start aven-server.service, or join Orion's local Aven client database for
T3 agents and aven-mcp.service.

Options:
  --status    Check server DB, client sync, aven-server, caddy, aven-mcp, and aven-mcp-tunnel
  --join      Join Orion's local Aven client ($CLIENT_DATA_PATH) via an invite from an existing device
  --force     Re-run 'aven server setup' even if the server SQLite DB already exists
  -h, --help  Show this help and post-setup steps
EOF
}

mode=""
force=false

set_mode() {
  local next_mode="$1" flag="$2"
  if [[ -n "$mode" && "$mode" != "$next_mode" ]]; then
    printf 'host-setup-aven: %s cannot be combined with --%s\n' "$flag" "$mode" >&2
    usage >&2
    exit 2
  fi
  mode="$next_mode"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --status)
      set_mode "status" "$1"
      shift
      ;;
    --join)
      set_mode "join" "$1"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    *)
      printf 'host-setup-aven: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

mode="${mode:-setup}"

if [[ "$force" == "true" && "$mode" != "setup" ]]; then
  printf 'host-setup-aven: --force cannot be combined with --%s\n' "$mode" >&2
  usage >&2
  exit 2
fi

# Return 0 if joined, 1 if not joined, 2 if aven emitted malformed JSON.
client_sync_join_state() {
  local status_json="" jq_rc=0
  if ! status_json="$("$AVEN_BIN" sync status --json 2>/dev/null)"; then
    return 1
  fi
  if [[ -z "$status_json" ]]; then
    printf 'host-setup-aven: "aven sync status --json" returned empty output.\n' >&2
    return 2
  fi
  jq -ef "$SYNC_JOINED_JQ_FILE" <<<"$status_json" >/dev/null || jq_rc=$?
  if [[ "$jq_rc" -eq 0 ]]; then
    return 0
  elif [[ "$jq_rc" -eq 1 ]]; then
    return 1
  fi
  printf 'host-setup-aven: failed to parse "aven sync status --json" (jq exit %s).\n' "$jq_rc" >&2
  return 2
}

if [[ "$mode" == "status" ]]; then
  rc=0
  if [[ -f "$SERVER_DATA_PATH" ]]; then
    printf 'Server database: present (%s)\n' "$SERVER_DATA_PATH"
  else
    printf 'Server database: missing (%s)\n' "$SERVER_DATA_PATH"
    rc=1
  fi
  if ! systemctl is-active --quiet aven-server; then
    rc=1
  fi
  if ! systemctl is-active --quiet caddy; then
    rc=1
  fi
  client_joined=false
  join_rc=0
  client_sync_join_state || join_rc=$?
  if [[ "$join_rc" -eq 0 ]]; then
    client_joined=true
  elif [[ "$join_rc" -eq 2 ]]; then
    rc=1
  fi
  for unit in aven-mcp aven-mcp-tunnel; do
    unit_props=""
    if ! unit_props="$(systemctl show -p ActiveState -p Result --value "$unit")"; then
      printf 'host-setup-aven: failed to inspect %s via systemctl show.\n' "$unit" >&2
      rc=1
      continue
    fi
    {
      IFS= read -r unit_active || true
      IFS= read -r unit_result || true
    } <<<"$unit_props"
    if [[ "$unit_active" == "failed" ]] || [[ -n "$unit_result" && "$unit_result" != "success" ]]; then
      rc=1
    elif [[ "$MCP_ENROLLED" == "true" && "$client_joined" == "true" && "$unit_active" != "active" ]]; then
      rc=1
    fi
  done
  printf '\nOrion client sync:\n'
  "$AVEN_BIN" sync status || true
  printf '\nSystemd units:\n'
  systemctl status "acme-$SYNC_DOMAIN" caddy aven-server aven-mcp aven-mcp-tunnel --no-pager || true
  exit "$rc"
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-aven: run as jungblee (not root) so Aven databases stay user-owned.\n' >&2
  exit 1
fi

if [[ "$mode" == "join" ]]; then
  join_rc=0
  client_sync_join_state || join_rc=$?
  if [[ "$join_rc" -eq 0 ]]; then
    printf 'Orion Aven client sync is already configured.\n'
    "$AVEN_BIN" sync status || true
  elif [[ "$join_rc" -eq 1 ]]; then
    "$AVEN_BIN" sync join
  else
    exit 1
  fi
  "$AVEN_BIN" config set sync.enabled true
  # Re-evaluate the actual condition paths rather than systemd's cached
  # ConditionResult (which stays "no" from boot before CLIENT_DATA_PATH existed).
  if [[ "$MCP_ENROLLED" == "true" ]]; then
    if [[ ! -f "$CLIENT_DATA_PATH" ]]; then
      printf 'host-setup-aven: expected client database at %s after join, but it is missing.\n' "$CLIENT_DATA_PATH" >&2
      exit 1
    fi
    systemctl_bin="$(command -v systemctl)"
    # shellcheck disable=SC2016
    sudo "$BASH" -euo pipefail -c '
      systemctl_bin="$1"
      mcp_token="$2"
      tunnel_token="$3"
      if [[ ! -f "$mcp_token" ]]; then
        printf "host-setup-aven: enrolled MCP token secret is missing: %s\n" "$mcp_token" >&2
        exit 1
      fi
      if [[ ! -f "$tunnel_token" ]]; then
        printf "host-setup-aven: enrolled MCP tunnel token secret is missing: %s\n" "$tunnel_token" >&2
        exit 1
      fi
      "$systemctl_bin" reset-failed aven-mcp 2>/dev/null || true
      "$systemctl_bin" restart aven-mcp
      "$systemctl_bin" reset-failed aven-mcp-tunnel 2>/dev/null || true
      "$systemctl_bin" restart aven-mcp-tunnel
    ' _ "$systemctl_bin" "$MCP_TOKEN_SECRET_PATH" "$MCP_TUNNEL_SECRET_PATH"
  fi
  systemctl status aven-mcp aven-mcp-tunnel --no-pager || true
  exit 0
fi

if [[ ! -f "$SERVER_DATA_PATH" || "$force" == "true" ]]; then
  if [[ "$force" == "true" ]]; then
    # Stop unconditionally so pending auto-restart timers cannot race SQLite setup.
    sudo systemctl stop aven-server
  fi
  "$AVEN_BIN" server setup --url "https://$SYNC_DOMAIN"
else
  printf 'Aven server database already exists at %s (use --force to re-run setup).\n' "$SERVER_DATA_PATH"
fi

if ! systemctl is-active --quiet aven-server; then
  sudo systemctl start aven-server
fi
systemctl status "acme-$SYNC_DOMAIN" caddy aven-server --no-pager || true
printf '\nNext on your first workstation:\n  host-setup-aven\n'
