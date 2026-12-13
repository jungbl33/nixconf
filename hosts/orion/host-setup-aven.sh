# host-setup: Initialize Orion Aven sync server, join Orion client sync, or check MCP/tunnel status
usage() {
  cat <<EOF
Usage: host-setup-aven [--status] [--join] [--force]

Initialize Orion's encrypted Aven sync server (https://$SYNC_DOMAIN) as jungblee,
start aven-server.service, or join Orion's local Aven client database for
T3 agents. Orion runs aven-sync until aven-mcp takes over sync.

Options:
  --status    Check server DB, client sync, aven-server, caddy, aven-sync, aven-mcp, and aven-mcp-tunnel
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

if [[ "$(id -un)" != "jungblee" ]]; then
  printf 'host-setup-aven: run as jungblee so Aven databases stay user-owned.\n' >&2
  exit 1
fi

if [[ "$mode" == "setup" ]]; then
  restore_server_needed=false
  # shellcheck disable=SC2329
  restore_server_on_exit() {
    local exit_rc=$?
    trap - EXIT INT TERM
    if [[ "$restore_server_needed" == "true" ]]; then
      restore_server_needed=false
      if ! systemctl is-active --quiet aven-server; then
        if ! sudo systemctl start aven-server || ! systemctl is-active --quiet aven-server; then
          printf 'host-setup-aven: failed to restore aven-server after setup interrupted or failed (exit %s).\n' "$exit_rc" >&2
        fi
      fi
    fi
    exit "$exit_rc"
  }
  trap restore_server_on_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [[ ! -f "$SERVER_DATA_PATH" || "$force" == "true" ]]; then
    if [[ "$force" == "true" ]]; then
      if systemctl is-active --quiet aven-server; then
        # Arm before stopping so SIGINT/SIGTERM mid-stop still restores the server.
        restore_server_needed=true
      elif [[ $? -ne 3 ]]; then
        printf 'host-setup-aven: cannot determine whether aven-server is active.\n' >&2
        exit 1
      fi
      # Stop even when activating so pending restarts cannot race SQLite setup.
      sudo systemctl stop aven-server
    fi
    "$AVEN_BIN" server setup --url "https://$SYNC_DOMAIN" --data "$SERVER_DATA_PATH"
  else
    printf 'Aven server database already exists at %s (use --force to re-run setup).\n' "$SERVER_DATA_PATH"
  fi
  if ! systemctl is-active --quiet aven-server; then
    sudo systemctl reset-failed aven-server 2>/dev/null || true
    restore_server_needed=false
    sudo systemctl start aven-server
  else
    restore_server_needed=false
  fi
  trap - EXIT INT TERM
  # A condition skip also returns success from systemctl start.
  if ! systemctl is-active --quiet aven-server; then
    printf 'host-setup-aven: aven-server did not start. Check systemctl status aven-server.\n' >&2
    exit 1
  fi
  systemctl status "acme-$SYNC_DOMAIN" caddy aven-server --no-pager || true
  printf '\nNext on your first workstation:\n  host-setup-aven\n'
  exit 0
fi

client=("$AVEN_BIN" --db "$CLIENT_DATA_PATH")
if [[ "$MCP_ENROLLED" == "true" ]]; then
  workers=(aven-mcp aven-mcp-tunnel)
else
  workers=(aven-sync)
fi

if [[ "$mode" == "join" ]]; then
  status_json="$("${client[@]}" sync status --json)" || exit 1
  state="$(jq -ersf "$SYNC_JOINED_JQ_FILE" <<<"$status_json")" || exit 1
  case "$state" in
    ready)
      printf 'Orion Aven client sync is already configured.\n'
      "${client[@]}" sync status
      ;;
    not-set-up|join-incomplete)
      "${client[@]}" sync join
      ;;
    *)
      printf 'host-setup-aven: cannot join while sync is %s. Check "aven sync status" to resume.\n' "$state" >&2
      exit 1
      ;;
  esac
  if [[ ! -f "$CLIENT_DATA_PATH" ]]; then
    printf 'host-setup-aven: missing client database after join: %s\n' "$CLIENT_DATA_PATH" >&2
    exit 1
  fi
  "${client[@]}" config set sync.enabled true
  # Check the root-only files directly. A cached boot-time ConditionResult
  # can predate both secret activation and the creation of the client database.
  if [[ "$MCP_ENROLLED" == "true" ]]; then
    for secret in "$MCP_TOKEN_SECRET_PATH" "$MCP_TUNNEL_SECRET_PATH"; do
      if ! sudo test -f "$secret"; then
        printf 'host-setup-aven: enrolled MCP secret is missing: %s\n' "$secret" >&2
        exit 1
      fi
    done
  fi
  sudo systemctl reset-failed "${workers[@]}" 2>/dev/null || true
  sudo systemctl restart "${workers[@]}"
  # A condition skip also returns success from systemctl restart.
  for unit in "${workers[@]}"; do
    if ! systemctl is-active --quiet "$unit"; then
      printf 'host-setup-aven: %s did not start. Check systemctl status %s.\n' "$unit" "$unit" >&2
      exit 1
    fi
  done
  systemctl status "${workers[@]}" --no-pager || true
  exit 0
fi

# Skip invoking `aven --db ... sync status` when the client DB is absent because
# upstream opens SQLite with create_if_missing + WAL/migrations, which would create
# an empty DB and satisfy ConditionPathExists on an unjoined host.
client_db_present=false
if [[ -f "$CLIENT_DATA_PATH" ]]; then
  client_db_present=true
  status_json="$("${client[@]}" sync status --json)" || exit 1
  state="$(jq -ersf "$SYNC_JOINED_JQ_FILE" <<<"$status_json")" || exit 1
else
  state="not-set-up"
fi

rc=0
if [[ -f "$SERVER_DATA_PATH" ]]; then
  printf 'Server database: present (%s)\n' "$SERVER_DATA_PATH"
else
  printf 'Server database: missing (%s)\n' "$SERVER_DATA_PATH"
  rc=1
fi
systemctl is-active --quiet aven-server || rc=1
systemctl is-active --quiet caddy || rc=1
if [[ "$state" != "ready" && "$state" != "not-set-up" ]]; then
  printf 'host-setup-aven: Orion client sync is %s.\n' "$state" >&2
  rc=1
fi

for unit in aven-sync aven-mcp aven-mcp-tunnel; do
  if ! props="$(systemctl show -p ActiveState -p Result "$unit")"; then
    printf 'host-setup-aven: failed to inspect %s via systemctl show.\n' "$unit" >&2
    rc=1
    continue
  fi
  active=""
  result=""
  while IFS='=' read -r key value; do
    case "$key" in
      ActiveState) active="$value" ;;
      Result) result="$value" ;;
    esac
  done <<<"$props"
  if [[ "$state" == "ready" && " ${workers[*]} " == *" $unit "* ]]; then
    [[ "$active" == "active" && "$result" == "success" ]] || rc=1
  elif [[ "$active" != "inactive" || ( "$result" != "success" && "$result" != "exec-condition" ) ]]; then
    rc=1
  fi
done
printf '\nOrion client sync:\n'
if [[ "$client_db_present" == "true" ]]; then
  "${client[@]}" sync status || rc=1
else
  printf 'Client database: not joined yet (%s)\n' "$CLIENT_DATA_PATH"
fi
printf '\nSystemd units:\n'
systemctl status "acme-$SYNC_DOMAIN" caddy aven-server aven-sync aven-mcp aven-mcp-tunnel --no-pager || true
exit "$rc"
