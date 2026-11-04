# host-setup: Configure Orion-to-Vega encrypted restic backup credentials and verify connectivity

usage() {
  cat <<'EOF'
Usage: host-setup-backup [--status] [--reset-credentials]

Store Orion's restic repository URL (with Vega append-only HTTP auth) and
encryption password under /var/lib/orion-backup-secrets/, then initialize or
verify connectivity to Vega's restic server.

Options:
  --status             Check credential files, timer status, and latest snapshot metadata
  --reset-credentials  Re-prompt for repository URL and encryption password
  -h, --help           Show this help message
EOF
}

mode="setup"
reset_creds=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --status)
      mode="status"
      shift
      ;;
    --reset-credentials)
      reset_creds=true
      shift
      ;;
    *)
      printf 'host-setup-backup: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && "$reset_creds" == "true" ]]; then
  printf 'host-setup-backup: --status cannot be combined with --reset-credentials\n' >&2
  exit 2
fi

secrets_dir="/var/lib/orion-backup-secrets"
repo_file="$secrets_dir/repository"
pw_file="$secrets_dir/repo-password"

check_status() {
  local ok=0
  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ -s "$repo_file" ]]; then
      printf 'Repository file: present (%s)\n' "$repo_file"
    else
      printf 'Repository file: missing (%s)\n' "$repo_file"
      ok=1
    fi
    if [[ -s "$pw_file" ]]; then
      printf 'Password file:   present (%s)\n' "$pw_file"
    else
      printf 'Password file:   missing (%s)\n' "$pw_file"
      ok=1
    fi
  fi

  if systemctl is-active --quiet restic-backups-orion-to-vega.timer; then
    printf 'Backup timer:    active\n'
  else
    printf 'Backup timer:    inactive\n'
    ok=1
  fi

  if [[ "$(id -u)" -eq 0 && -s "$repo_file" && -s "$pw_file" ]]; then
    if restic --repository-file "$repo_file" --password-file "$pw_file" snapshots --latest 1 --compact >/dev/null 2>&1; then
      printf 'Repository:      reachable\n'
    else
      printf 'Repository:      unreachable or uninitialized\n'
      ok=1
    fi
  fi

  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  check_status
  exit $?
fi

if [[ "$(id -u)" -ne 0 ]]; then
  if [[ "$reset_creds" == "true" ]]; then
    exec sudo "$0" --reset-credentials
  else
    exec sudo "$0"
  fi
fi

umask 077
install -d -m 0700 -o root -g root "$secrets_dir"

tmp_repo=""
tmp_pw=""
cleanup() {
  rm -f -- "${tmp_repo:-}" "${tmp_pw:-}"
}
trap cleanup EXIT

if [[ ! -s "$repo_file" || "$reset_creds" == "true" ]]; then
  printf 'Enter Vega restic repository URL (e.g. rest:http://orion:<http-pass>@vega:8000/orion): ' >&2
  IFS= read -rs repo_url
  printf '\n' >&2
  if [[ ! "$repo_url" =~ ^rest:https?://.+/.+ ]]; then
    printf 'host-setup-backup: repository URL must start with rest:http:// or rest:https://\n' >&2
    exit 1
  fi
  tmp_repo="$(mktemp "$secrets_dir/.repository.XXXXXX")"
  printf '%s\n' "$repo_url" >"$tmp_repo"
  chmod 0400 "$tmp_repo"
  mv -f -- "$tmp_repo" "$repo_file"
  tmp_repo=""
fi

if [[ ! -s "$pw_file" || "$reset_creds" == "true" ]]; then
  printf 'Enter Orion restic repository encryption password (must match Vega maintenance key): ' >&2
  IFS= read -rs repo_pw
  printf '\n' >&2
  if [[ -z "$repo_pw" ]]; then
    printf 'host-setup-backup: encryption password must not be empty\n' >&2
    exit 1
  fi
  tmp_pw="$(mktemp "$secrets_dir/.repo-password.XXXXXX")"
  printf '%s\n' "$repo_pw" >"$tmp_pw"
  chmod 0400 "$tmp_pw"
  mv -f -- "$tmp_pw" "$pw_file"
  tmp_pw=""
fi

if ! restic --repository-file "$repo_file" --password-file "$pw_file" cat config --no-lock >/dev/null 2>&1; then
  printf 'Initializing new encrypted restic repository on Vega...\n'
  restic --repository-file "$repo_file" --password-file "$pw_file" init
fi

printf '\nOrion-to-Vega restic backup credentials verified.\n'
printf 'Run your first live backup with:\n'
printf '  sudo systemctl start restic-backups-orion-to-vega.service\n'
