# host-setup: Configure Aven client sync, enable sync daemon, or generate a device invite
usage() {
  cat <<'EOF'
Usage: host-setup-aven [--status] [--invite] [--daemon-only] [--force]

Enroll this workstation as an Aven sync client, enable sync, and install its
user daemon, or generate an invitation for additional devices.

Options:
  --status       Show sync.enabled setting and 'aven sync status'
  --invite       Run 'aven sync invite' to pair another laptop or phone
  --daemon-only  Enable sync and install/refresh the background daemon without sync setup
  --force        Re-run 'aven sync setup' even when sync.enabled is already true
  -h, --help     Show this help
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
    --invite)
      mode="invite"
      shift
      ;;
    --daemon-only)
      mode="daemon"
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

if [[ "$mode" != "status" && "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-aven: run as jungblee without sudo so Aven config and daemon state stay user-owned.\n' >&2
  exit 1
fi

case "$mode" in
  status)
    sync_enabled="$("$AVEN_BIN" config get sync.enabled 2>/dev/null | tr -d '[:space:]' || true)"
    printf 'sync.enabled: %s\n' "${sync_enabled:-unset}"
    "$AVEN_BIN" sync status || true
    if [[ "$sync_enabled" == "true" ]]; then
      exit 0
    fi
    exit 1
    ;;
  invite)
    exec "$AVEN_BIN" sync invite
    ;;
  daemon)
    "$AVEN_BIN" config set sync.enabled true
    exec "$AVEN_BIN" daemon install
    ;;
  setup)
    sync_enabled="$("$AVEN_BIN" config get sync.enabled 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$sync_enabled" == "true" && "$force" == "false" ]]; then
      printf "Aven client sync is already enabled (use --invite to add a device or --force to re-setup).\n"
      exit 0
    fi
    "$AVEN_BIN" sync setup
    "$AVEN_BIN" config set sync.enabled true
    "$AVEN_BIN" daemon install
    ;;
esac
