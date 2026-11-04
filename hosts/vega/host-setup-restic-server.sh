# host-setup: Initialize Vega's Tailscale-only Restic REST backup server and Orion credentials

usage() {
  cat <<'EOF'
Usage: host-setup-restic-server [--status] [--rotate-http-password] [--set-orion-password]

Initialize Vega's Tailscale-only append-only Restic REST server (/srv/restic,
port 8000) and provision credentials for Orion's encrypted backups.

Options:
  --status               Check restic-rest-server, htpasswd, maintenance timer, and repo state
  --rotate-http-password Regenerate Orion's HTTP upload password in htpasswd
  --set-orion-password   Prompt for (or replace) Orion's restic repo encryption password used for local prune/check
  -h, --help             Show this help message
EOF
}

mode="setup"
rotate_http=false
set_orion_pw=false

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
    --rotate-http-password)
      rotate_http=true
      shift
      ;;
    --set-orion-password)
      set_orion_pw=true
      shift
      ;;
    *)
      printf 'host-setup-restic-server: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && ("$rotate_http" == "true" || "$set_orion_pw" == "true") ]]; then
  printf 'host-setup-restic-server: --status cannot be combined with write flags\n' >&2
  exit 2
fi

secrets_dir="/var/lib/vega-restic-secrets"
htpasswd_file="$secrets_dir/htpasswd"
orion_pw_file="$secrets_dir/orion-password"
repo_dir="/srv/restic/orion"
local_endpoint="http://127.0.0.1:8000"

check_status() {
  local ok=0
  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ -s "$htpasswd_file" ]]; then
      printf 'htpasswd:             present (%s)\n' "$htpasswd_file"
    else
      printf 'htpasswd:             missing (%s)\n' "$htpasswd_file"
      ok=1
    fi
    if [[ -s "$orion_pw_file" ]]; then
      printf 'Orion prune password: present (%s)\n' "$orion_pw_file"
    else
      printf 'Orion prune password: missing (%s)\n' "$orion_pw_file"
      ok=1
    fi
  fi

  if systemctl is-active --quiet restic-rest-server.socket; then
    printf 'restic-rest-server:   socket active\n'
  else
    printf 'restic-rest-server:   socket inactive\n'
    ok=1
  fi

  local http_code
  http_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$local_endpoint/orion/" || true)"
  if [[ "$http_code" == "401" ]]; then
    printf 'Auth endpoint check:  ok (HTTP 401 unauthorized without credentials)\n'
  else
    printf 'Auth endpoint check:  unexpected HTTP %s (%s/orion/)\n' "${http_code:-none}" "$local_endpoint"
    ok=1
  fi

  if [[ -f "$repo_dir/config" ]]; then
    printf 'Orion repo:           initialized (%s)\n' "$repo_dir"
  else
    printf 'Orion repo:           not yet initialized (%s)\n' "$repo_dir"
  fi

  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  check_status
  exit $?
fi

if [[ "$(id -u)" -ne 0 ]]; then
  args=()
  [[ "$rotate_http" == "true" ]] && args+=(--rotate-http-password)
  [[ "$set_orion_pw" == "true" ]] && args+=(--set-orion-password)
  exec sudo "$0" "${args[@]}"
fi

umask 077
install -d -m 0750 -o root -g restic "$secrets_dir"
install -d -m 0750 -o restic -g restic /srv/restic

tmp_ht=""
tmp_pw=""
cleanup() {
  rm -f -- "${tmp_ht:-}" "${tmp_pw:-}"
}
trap cleanup EXIT

generated_http_pw=""
if [[ ! -s "$htpasswd_file" || "$rotate_http" == "true" ]]; then
  generated_http_pw="$(openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 32)"
  tmp_ht="$(mktemp "$secrets_dir/.htpasswd.XXXXXX")"
  if [[ -s "$htpasswd_file" ]]; then
    cp -- "$htpasswd_file" "$tmp_ht"
    printf '%s\n' "$generated_http_pw" | htpasswd -B -C 10 -i "$tmp_ht" orion >/dev/null
  else
    printf '%s\n' "$generated_http_pw" | htpasswd -B -C 10 -c -i "$tmp_ht" orion >/dev/null
  fi
  chown root:restic "$tmp_ht"
  chmod 0640 "$tmp_ht"
  mv -f -- "$tmp_ht" "$htpasswd_file"
  tmp_ht=""
fi

if [[ ! -s "$orion_pw_file" || "$set_orion_pw" == "true" ]]; then
  printf 'Enter Orion restic repository encryption password (leave blank to generate a new 32-char key): ' >&2
  IFS= read -rs repo_pw
  printf '\n' >&2
  generated_repo_pw=""
  if [[ -z "$repo_pw" ]]; then
    repo_pw="$(openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 32)"
    generated_repo_pw="$repo_pw"
  fi
  tmp_pw="$(mktemp "$secrets_dir/.orion-password.XXXXXX")"
  printf '%s\n' "$repo_pw" >"$tmp_pw"
  chown root:restic "$tmp_pw"
  chmod 0440 "$tmp_pw"
  mv -f -- "$tmp_pw" "$orion_pw_file"
  tmp_pw=""
else
  generated_repo_pw=""
fi

systemctl restart restic-rest-server.socket
systemctl restart restic-rest-server.service

http_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$local_endpoint/orion/" || true)"
if [[ "$http_code" != "401" ]]; then
  printf 'host-setup-restic-server: expected HTTP 401 from %s/orion/, got %s\n' "$local_endpoint" "${http_code:-none}" >&2
  exit 1
fi

printf '\nVega Restic REST server is ready (Tailscale-only, append-only, private repos).\n'
if [[ -n "$generated_http_pw" ]]; then
  printf '  Orion repository URL (save to 1Password & pass to Orion host-setup backup):\n'
  printf '    rest:http://orion:%s@vega:8000/orion\n' "$generated_http_pw"
fi
if [[ -n "$generated_repo_pw" ]]; then
  printf '  Generated Orion repo encryption password (SAVE TO 1PASSWORD — required for restore):\n'
  printf '    %s\n' "$generated_repo_pw"
fi
