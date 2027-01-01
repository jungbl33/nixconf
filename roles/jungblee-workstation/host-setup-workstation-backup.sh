# host-setup: Configure workstation-to-Vega encrypted append-only restic backup credentials

usage() {
  cat <<EOF
Usage: host-setup-workstation-backup [--status] [--reset-credentials]

Store ${HOST_NAME:-workstation}'s append-only Vega restic repository URL and
encryption password under /var/lib/workstation-backup-secrets/, then initialize
or verify connectivity to Vega's Tailscale restic server.

Options:
  --status             Check credentials, timer, AC-power/Vega reachability, and latest snapshot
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
      printf 'host-setup-workstation-backup: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && "$reset_creds" == "true" ]]; then
  printf 'host-setup-workstation-backup: --status cannot be combined with --reset-credentials\n' >&2
  exit 2
fi

host_name="${HOST_NAME:-workstation}"
secrets_dir="/var/lib/workstation-backup-secrets"
repo_file="$secrets_dir/repository"
pw_file="$secrets_dir/repo-password"

check_status() {
  local ok=0
  if systemctl is-active --quiet restic-backups-workstation-to-vega.timer; then
    printf 'Backup timer:    active\n'
  else
    printf 'Backup timer:    inactive\n'
    ok=1
  fi

  local svc_props active_state="" result="" condition_result="" condition_ts="" exit_ts="" k v
  if svc_props="$(systemctl show --no-pager -p ActiveState -p Result -p ConditionResult -p ConditionTimestamp -p ExecMainExitTimestamp restic-backups-workstation-to-vega.service 2>/dev/null)"; then
    while IFS='=' read -r k v; do
      case "$k" in
        ActiveState) active_state="$v" ;;
        Result) result="$v" ;;
        ConditionResult) condition_result="$v" ;;
        ConditionTimestamp) condition_ts="$v" ;;
        ExecMainExitTimestamp) exit_ts="$v" ;;
      esac
    done <<<"$svc_props"
    local condition_label="${condition_result:-unknown}"
    if [[ "$condition_result" == "no" && -z "$condition_ts" ]]; then
      condition_label="not-evaluated"
    elif [[ "$condition_result" == "no" ]]; then
      condition_label="skipped (battery or credentials missing)"
    fi
    printf 'Backup service:  %s (result=%s, condition=%s, last_exit=%s)\n' \
      "${active_state:-unknown}" "${result:-unknown}" "$condition_label" "${exit_ts:-never}"
    if [[ "$active_state" == "failed" ]] || [[ -n "$result" && "$result" != "success" ]]; then
      ok=1
    fi
  else
    printf 'Backup service:  unable to query systemd unit state\n' >&2
    ok=1
  fi

  if curl --silent --output /dev/null --connect-timeout 2 --max-time 3 http://vega:8000/; then
    printf 'Vega endpoint:   reachable (http://vega:8000/)\n'
  else
    printf 'Vega endpoint:   unreachable (offline runs skip cleanly)\n'
  fi

  if [[ "$(id -u)" -ne 0 ]]; then
    printf 'Credentials/repo: not seen without root (run sudo host-setup-workstation-backup --status)\n'
    return "$ok"
  fi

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

  if [[ -s "$repo_file" && -s "$pw_file" ]]; then
    local snapshots
    if snapshots="$(restic --repository-file "$repo_file" --password-file "$pw_file" snapshots --latest 1 --json 2>/dev/null)"; then
      printf 'Repository:      reachable\n'
      if [[ "$snapshots" == '[]' ]]; then
        printf 'Snapshots:       none yet\n'
      else
        printf 'Latest snapshot: present\n'
      fi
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
  printf 'Enter Vega restic repository URL (e.g. rest:http://%s:<http-pass>@vega:8000/%s): ' "$host_name" "$host_name" >&2
  IFS= read -rs repo_url
  printf '\n' >&2
  if [[ ! "$repo_url" =~ ^rest:https?://.+/.+ ]]; then
    printf 'host-setup-workstation-backup: repository URL must start with rest:http:// or rest:https://\n' >&2
    exit 1
  fi
  tmp_repo="$(mktemp "$secrets_dir/.repository.XXXXXX")"
  printf '%s\n' "$repo_url" >"$tmp_repo"
  chmod 0400 "$tmp_repo"
  mv -f -- "$tmp_repo" "$repo_file"
  tmp_repo=""
fi

if [[ ! -s "$pw_file" || "$reset_creds" == "true" ]]; then
  printf 'Enter %s restic encryption password (must match Vega maintenance key): ' "$host_name" >&2
  IFS= read -rs repo_pw
  printf '\n' >&2
  if [[ -z "$repo_pw" ]]; then
    printf 'host-setup-workstation-backup: encryption password must not be empty\n' >&2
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

printf '\nWorkstation-to-Vega restic backup credentials verified for %s.\n' "$host_name"
printf 'Run your first live backup on AC power with:\n'
printf '  sudo systemctl start restic-backups-workstation-to-vega.service\n'
printf '  sudo host-setup-workstation-backup --status\n'
