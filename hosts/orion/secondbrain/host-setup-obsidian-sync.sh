# host-setup: Install Obsidian Headless and link SecondBrain sync on Orion
usage() {
  cat <<'EOF'
Usage: host-setup-obsidian-sync [--status] [--upgrade] [--force] [--vault <name-or-id>]

Install obsidian-headless into ~/.local, authenticate, link SecondBrain, and restart
the obsidian-sync.service user unit on Orion.

Options:
  --status              Check ob binary, auth token, vault path, and systemd unit
  --upgrade             Reinstall/upgrade obsidian-headless via npm into ~/.local
  --force               Re-run ob login and ob sync-setup even if already configured
  --vault <name-or-id>  Remote vault name or ID (skips interactive prompt)
  -h, --help            Show this help
EOF
}

mode="setup"
upgrade=false
force=false
vault_ref=""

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
    --upgrade)
      upgrade=true
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    --vault)
      if [[ $# -lt 2 || -z "$2" ]]; then
        printf 'host-setup-obsidian-sync: missing or empty value for --vault\n' >&2
        exit 2
      fi
      vault_ref="$2"
      shift 2
      ;;
    *)
      printf 'host-setup-obsidian-sync: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && ( "$upgrade" == "true" || "$force" == "true" || -n "$vault_ref" ) ]]; then
  printf 'host-setup-obsidian-sync: --status cannot be combined with --upgrade, --force, or --vault\n' >&2
  exit 2
fi

check_prereqs() {
  local ok=0
  if [[ -x "$OB_BIN" ]]; then
    printf 'ob binary: %s\n' "$OB_BIN"
  else
    printf 'ob binary: missing (%s)\n' "$OB_BIN"
    ok=1
  fi
  if [[ -s "$AUTH_TOKEN" ]]; then
    printf 'auth token: present (%s)\n' "$AUTH_TOKEN"
  else
    printf 'auth token: missing (%s)\n' "$AUTH_TOKEN"
    ok=1
  fi
  if [[ -d "$VAULT_PATH" ]]; then
    printf 'vault dir: present (%s)\n' "$VAULT_PATH"
  else
    printf 'vault dir: missing (%s)\n' "$VAULT_PATH"
    ok=1
  fi
  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  rc=0
  check_prereqs || rc=1
  if [[ -x "$OB_BIN" && -d "$VAULT_PATH" ]]; then
    "$OB_BIN" sync-status --path "$VAULT_PATH" || rc=1
  fi
  if ! systemctl --user is-active --quiet obsidian-sync.service; then
    rc=1
  fi
  systemctl --user status obsidian-sync.service --no-pager || rc=1
  exit "$rc"
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-obsidian-sync: run as %s without sudo so ~/.local and %s stay user-owned.\n' "$USER_NAME" "$VAULT_PATH" >&2
  exit 1
fi

if [[ ! -x "$OB_BIN" || "$upgrade" == "true" ]]; then
  npm install --global --prefix "$HOME_DIR/.local" obsidian-headless
fi

if [[ ! -s "$AUTH_TOKEN" || "$force" == "true" ]]; then
  "$OB_BIN" login
fi

mkdir -p "$VAULT_PATH"

needs_link=false
if [[ "$force" == "true" || -n "$vault_ref" ]]; then
  needs_link=true
else
  status_rc=0
  "$OB_BIN" sync-status --path "$VAULT_PATH" >/dev/null 2>&1 || status_rc=$?
  case "$status_rc" in
    0) ;;
    3) needs_link=true ;; # Obsidian Headless found no sync configuration.
    *)
      printf 'host-setup-obsidian-sync: sync-status failed (exit %s). Leaving the link unchanged.\n' "$status_rc" >&2
      exit "$status_rc"
      ;;
  esac
fi

if [[ "$needs_link" == "true" ]]; then
  if [[ -z "$vault_ref" ]]; then
    "$OB_BIN" sync-list-remote
    read -r -p "Remote vault name or ID: " vault_ref || true
  fi
  if [[ -z "$vault_ref" ]]; then
    printf 'host-setup-obsidian-sync: no vault name or ID provided.\n' >&2
    exit 1
  fi
  "$OB_BIN" sync-setup --vault "$vault_ref" --path "$VAULT_PATH"
else
  printf 'Vault sync is already linked for %s (use --force to reconfigure).\n' "$VAULT_PATH"
fi

systemctl --user cat obsidian-sync.service >/dev/null
systemctl --user reset-failed obsidian-sync.service
systemctl --user restart obsidian-sync.service
systemctl --user status obsidian-sync.service --no-pager
