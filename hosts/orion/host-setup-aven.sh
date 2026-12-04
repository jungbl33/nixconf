# host-setup: Initialize Aven sync server on Orion and start aven-server.service
usage() {
  cat <<EOF
Usage: host-setup-aven [--status] [--force]

Initialize Orion's encrypted Aven sync server (https://$SYNC_DOMAIN) as jungblee
and start aven-server.service.

Options:
  --status    Check $SERVER_DATA_PATH and systemd units (exits non-zero if down)
  --force     Re-run 'aven server setup' even if the server SQLite DB already exists
  -h, --help  Show this help and post-setup steps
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
      printf 'host-setup-aven: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && "$force" == "true" ]]; then
  printf 'host-setup-aven: --force cannot be combined with --status\n' >&2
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
  systemctl status "acme-$SYNC_DOMAIN" caddy aven-server --no-pager || true
  exit "$rc"
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-aven: run as jungblee (not root) so %s stays user-owned.\n' "$SERVER_DATA_PATH" >&2
  exit 1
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
