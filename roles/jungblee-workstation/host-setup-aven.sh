# host-setup: Configure Aven client sync, join via invite, enable sync daemon, or generate a device invite
usage() {
  cat <<'EOF'
Usage: host-setup-aven [--status] [--join] [--invite] [--daemon-only] [--force]

Enroll this workstation as an Aven sync client, join an existing sync group via
invite, enable sync and install its user daemon, or generate a device invite.

Options:
  --status       Show sync.enabled setting and 'aven sync status'
  --join         Run 'aven sync join' to pair this workstation with an existing device invite
  --invite       Run 'aven sync invite' to pair another laptop or phone
  --daemon-only  Enable sync and install/refresh the background daemon without sync setup
  --force        Re-run 'aven sync setup' even when sync is already joined
  -h, --help     Show this help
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
    --invite)
      set_mode "invite" "$1"
      shift
      ;;
    --daemon-only)
      set_mode "daemon-only" "$1"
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

if [[ "$mode" != "status" && "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-aven: run as %s without sudo so Aven config and daemon state stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

# Return 0 if joined, 1 if not joined, 2 if aven emitted malformed JSON.
sync_join_state() {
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

case "$mode" in
  status)
    sync_enabled="$("$AVEN_BIN" config get sync.enabled 2>/dev/null | tr -d '[:space:]' || true)"
    printf 'sync.enabled: %s\n' "${sync_enabled:-unset}"
    "$AVEN_BIN" sync status || true
    join_rc=0
    sync_join_state || join_rc=$?
    if [[ "$sync_enabled" == "true" && "$join_rc" -eq 0 ]]; then
      exit 0
    fi
    exit 1
    ;;
  invite)
    exec "$AVEN_BIN" sync invite
    ;;
  join)
    sync_enabled="$("$AVEN_BIN" config get sync.enabled 2>/dev/null | tr -d '[:space:]' || true)"
    join_rc=0
    sync_join_state || join_rc=$?
    if [[ "$join_rc" -eq 0 ]]; then
      if [[ "$sync_enabled" == "true" ]]; then
        printf "Aven client sync is already joined and enabled (use --daemon-only to refresh the daemon or --invite to add a device).\n"
        exit 0
      fi
      printf "Aven client sync is already joined; enabling sync and refreshing the daemon.\n"
    elif [[ "$join_rc" -eq 1 ]]; then
      "$AVEN_BIN" sync join
    else
      exit 1
    fi
    "$AVEN_BIN" config set sync.enabled true
    "$AVEN_BIN" daemon install
    ;;
  daemon-only)
    "$AVEN_BIN" config set sync.enabled true
    exec "$AVEN_BIN" daemon install
    ;;
  setup)
    sync_enabled="$("$AVEN_BIN" config get sync.enabled 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$force" == "false" ]]; then
      join_rc=0
      sync_join_state || join_rc=$?
      if [[ "$join_rc" -eq 0 ]]; then
        if [[ "$sync_enabled" == "true" ]]; then
          printf "Aven client sync is already configured (use --invite to add a device or --force to re-setup).\n"
          exit 0
        fi
        printf "Aven client sync is already joined; enabling sync and refreshing the daemon (use --force to re-setup).\n"
      elif [[ "$join_rc" -eq 1 ]]; then
        "$AVEN_BIN" sync setup
      else
        exit 1
      fi
    else
      "$AVEN_BIN" sync setup
    fi
    "$AVEN_BIN" config set sync.enabled true
    "$AVEN_BIN" daemon install
    ;;
esac
