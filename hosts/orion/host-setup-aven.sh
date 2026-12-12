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
  for unit in aven-mcp aven-mcp-tunnel; do
    if [[ "$(systemctl show -p ActiveState --value "$unit" 2>/dev/null || true)" == "failed" ]]; then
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
  status_json="$("$AVEN_BIN" sync status --json 2>/dev/null || true)"
  if [[ -n "$status_json" ]] && jq -ef "$SYNC_JOINED_JQ_FILE" <<<"$status_json" >/dev/null 2>&1; then
    printf 'Orion Aven client sync is already configured.\n'
    "$AVEN_BIN" sync status || true
  else
    "$AVEN_BIN" sync join
  fi
  "$AVEN_BIN" config set sync.enabled true
  # Re-evaluate the actual condition paths rather than systemd's cached
  # ConditionResult (which stays "no" from boot before CLIENT_DATA_PATH existed).
  if [[ "$MCP_ENROLLED" == "true" && -f "$CLIENT_DATA_PATH" ]]; then
    # shellcheck disable=SC2016
    sudo "$BASH" -euo pipefail -c '
      mcp_token="$1"
      tunnel_token="$2"
      if [[ -f "$mcp_token" ]]; then
        systemctl reset-failed aven-mcp 2>/dev/null || true
        systemctl restart aven-mcp
        if [[ -f "$tunnel_token" ]]; then
          systemctl reset-failed aven-mcp-tunnel 2>/dev/null || true
          systemctl restart aven-mcp-tunnel
        fi
      fi
    ' _ "$MCP_TOKEN_SECRET_PATH" "$MCP_TUNNEL_SECRET_PATH"
  fi
  systemctl status aven-mcp aven-mcp-tunnel --no-pager || true
  exit 0
fi

if [[ ! -f "$SERVER_DATA_PATH" || "$force" == "true" ]]; then
  if [[ "$force" == "true" ]] && systemctl is-active --quiet aven-server; then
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
