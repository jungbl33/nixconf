# host-setup: Initialize Vega's Tailscale-only Restic REST backup server and Orion/R2 credentials

usage() {
  cat <<'EOF'
Usage: host-setup-restic-server [--status] [--rotate-http-password] [--set-orion-password] [--setup-r2] [--add-client <host>]

Initialize Vega's Tailscale-only append-only Restic REST server (/srv/restic,
port 8000), Orion's local maintenance credentials, optional weekly off-site copy
to Cloudflare R2, and additional private append-only workstation clients.

Options:
  --status               Check restic-rest-server, htpasswd, maintenance/R2 timers, and repo state
  --rotate-http-password Regenerate Orion's HTTP upload password in htpasswd
  --set-orion-password   Prompt for (or replace) Orion's restic repo encryption password used for local prune/check
  --setup-r2             Configure (or update) Cloudflare R2 credentials and initialize the R2 repo for weekly restic copy
  --add-client <host>    Provision a private append-only client (torvalds, turing, or neumann) in htpasswd and store its maintenance key
  -h, --help             Show this help message
EOF
}

mode="setup"
rotate_http=false
set_orion_pw=false
setup_r2=false
add_client=""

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
    --setup-r2)
      setup_r2=true
      shift
      ;;
    --add-client)
      shift
      add_client="${1:-}"
      case "$add_client" in
        torvalds | turing | neumann) ;;
        *)
          printf 'host-setup-restic-server: --add-client expects torvalds, turing, or neumann\n' >&2
          exit 2
          ;;
      esac
      shift
      ;;
    *)
      printf 'host-setup-restic-server: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && ("$rotate_http" == "true" || "$set_orion_pw" == "true" || "$setup_r2" == "true" || -n "$add_client") ]]; then
  printf 'host-setup-restic-server: --status cannot be combined with write flags\n' >&2
  exit 2
fi

if [[ -n "$add_client" && ("$rotate_http" == "true" || "$set_orion_pw" == "true" || "$setup_r2" == "true") ]]; then
  printf 'host-setup-restic-server: --add-client cannot be combined with other write flags\n' >&2
  exit 2
fi

if [[ "$setup_r2" == "true" && ("$rotate_http" == "true" || "$set_orion_pw" == "true") ]]; then
  printf 'host-setup-restic-server: --setup-r2 cannot be combined with --rotate-http-password or --set-orion-password\n' >&2
  exit 2
fi

secrets_dir="/var/lib/vega-restic-secrets"
htpasswd_file="$secrets_dir/htpasswd"
orion_pw_file="$secrets_dir/orion-password"
r2_repo_file="$secrets_dir/r2-repository"
r2_pw_file="$secrets_dir/r2-password"
r2_env_file="$secrets_dir/r2-env"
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

    local r2_count=0
    [[ -s "$r2_repo_file" ]] && r2_count=$((r2_count + 1))
    [[ -s "$r2_pw_file" ]] && r2_count=$((r2_count + 1))
    [[ -s "$r2_env_file" ]] && r2_count=$((r2_count + 1))
    if [[ "$r2_count" -eq 3 ]]; then
      printf 'R2 off-site copy:     configured (%s)\n' "$r2_repo_file"
    elif [[ "$r2_count" -eq 0 ]]; then
      printf 'R2 off-site copy:     not configured (optional; run --setup-r2)\n'
    else
      printf 'R2 off-site copy:     incomplete (%d/3 files under %s)\n' "$r2_count" "$secrets_dir"
      ok=1
    fi
  fi

  if systemctl is-active --quiet restic-rest-server.socket; then
    printf 'restic-rest-server:   socket active\n'
  else
    printf 'restic-rest-server:   socket inactive\n'
    ok=1
  fi

  if systemctl is-active --quiet restic-copy-orion-to-r2.timer; then
    printf 'R2 copy timer:        active\n'
  else
    printf 'R2 copy timer:        inactive\n'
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
  [[ "$setup_r2" == "true" ]] && args+=(--setup-r2)
  [[ -n "$add_client" ]] && args+=(--add-client "$add_client")
  exec sudo "$0" "${args[@]}"
fi

umask 077
install -d -m 0750 -o root -g restic "$secrets_dir"
install -d -m 0750 -o restic -g restic /srv/restic

tmp_ht=""
tmp_pw=""
tmp_r2_repo=""
tmp_r2_pw=""
tmp_r2_env=""
r2_err_file=""
cleanup() {
  rm -f -- "${tmp_ht:-}" "${tmp_pw:-}" "${tmp_r2_repo:-}" "${tmp_r2_pw:-}" "${tmp_r2_env:-}" "${r2_err_file:-}"
}
trap cleanup EXIT

if [[ -n "$add_client" ]]; then
  client_pw_file="$secrets_dir/${add_client}-password"
  client_http_pw="$(openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 32)"
  tmp_ht="$(mktemp "$secrets_dir/.htpasswd.XXXXXX")"
  if [[ -s "$htpasswd_file" ]]; then
    cp -- "$htpasswd_file" "$tmp_ht"
    printf '%s\n' "$client_http_pw" | htpasswd -B -C 10 -i "$tmp_ht" "$add_client" >/dev/null
  else
    printf '%s\n' "$client_http_pw" | htpasswd -B -C 10 -c -i "$tmp_ht" "$add_client" >/dev/null
  fi
  chown root:restic "$tmp_ht"
  chmod 0640 "$tmp_ht"
  mv -f -- "$tmp_ht" "$htpasswd_file"
  tmp_ht=""

  generated_client_pw=""
  if [[ -s "$client_pw_file" ]]; then
    printf 'Enter %s restic repo encryption password (leave blank to keep existing key): ' "$add_client" >&2
    IFS= read -rs client_repo_pw
    printf '\n' >&2
    if [[ -n "$client_repo_pw" ]]; then
      tmp_pw="$(mktemp "$secrets_dir/.${add_client}-password.XXXXXX")"
      printf '%s\n' "$client_repo_pw" >"$tmp_pw"
      chown root:restic "$tmp_pw"
      chmod 0440 "$tmp_pw"
      mv -f -- "$tmp_pw" "$client_pw_file"
      tmp_pw=""
    fi
  else
    printf 'Enter %s restic repo encryption password (leave blank to generate a new 32-char key): ' "$add_client" >&2
    IFS= read -rs client_repo_pw
    printf '\n' >&2
    if [[ -z "$client_repo_pw" ]]; then
      client_repo_pw="$(openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 32)"
      generated_client_pw="$client_repo_pw"
    fi
    tmp_pw="$(mktemp "$secrets_dir/.${add_client}-password.XXXXXX")"
    printf '%s\n' "$client_repo_pw" >"$tmp_pw"
    chown root:restic "$tmp_pw"
    chmod 0440 "$tmp_pw"
    mv -f -- "$tmp_pw" "$client_pw_file"
    tmp_pw=""
  fi

  systemctl restart restic-rest-server.socket
  systemctl restart restic-rest-server.service

  http_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$local_endpoint/${add_client}/" || true)"
  if [[ "$http_code" != "401" ]]; then
    printf 'host-setup-restic-server: expected HTTP 401 from %s/%s/, got %s\n' "$local_endpoint" "$add_client" "${http_code:-none}" >&2
    exit 1
  fi

  printf '\nWorkstation append-only client %s is provisioned on Vega.\n' "$add_client"
  printf '  Repository URL (save to 1Password & pass to %s host-setup workstation-backup):\n' "$add_client"
  printf '    rest:http://%s:%s@vega:8000/%s\n' "$add_client" "$client_http_pw" "$add_client"
  if [[ -n "$generated_client_pw" ]]; then
    printf '  Generated %s repo encryption password (SAVE TO 1PASSWORD — required for restore):\n' "$add_client"
    printf '    %s\n' "$generated_client_pw"
  fi
  exit 0
fi

if [[ "$setup_r2" == "true" ]]; then
  if [[ ! -f "$repo_dir/config" || ! -s "$orion_pw_file" ]]; then
    printf 'host-setup-restic-server: Orion repo (%s/config) and %s must exist before --setup-r2\n' "$repo_dir" "$orion_pw_file" >&2
    exit 1
  fi

  printf 'Enter Cloudflare R2 restic repository URL (e.g. s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/orion): ' >&2
  IFS= read -r r2_repo_url
  if [[ ! "$r2_repo_url" =~ ^s3:https://[^[:space:]]+$ ]]; then
    printf 'host-setup-restic-server: R2 repository URL must match s3:https://... without whitespace\n' >&2
    exit 1
  fi

  printf 'Enter Cloudflare R2 Access Key ID: ' >&2
  IFS= read -r r2_access_key
  if [[ -z "$r2_access_key" || "$r2_access_key" =~ [[:space:]\"\'\\] ]]; then
    printf 'host-setup-restic-server: invalid R2 Access Key ID\n' >&2
    exit 1
  fi

  printf 'Enter Cloudflare R2 Secret Access Key: ' >&2
  IFS= read -rs r2_secret_key
  printf '\n' >&2
  if [[ -z "$r2_secret_key" || "$r2_secret_key" =~ [[:space:]\"\'\\] ]]; then
    printf 'host-setup-restic-server: invalid R2 Secret Access Key\n' >&2
    exit 1
  fi

  printf 'Enter R2 restic repo encryption password (leave blank to reuse Orion repo password — recommended): ' >&2
  IFS= read -rs r2_repo_pw
  printf '\n' >&2

  tmp_r2_repo="$(mktemp "$secrets_dir/.r2-repository.XXXXXX")"
  printf '%s\n' "$r2_repo_url" >"$tmp_r2_repo"
  chown root:restic "$tmp_r2_repo"
  chmod 0440 "$tmp_r2_repo"

  tmp_r2_pw="$(mktemp "$secrets_dir/.r2-password.XXXXXX")"
  if [[ -z "$r2_repo_pw" ]]; then
    cp -- "$orion_pw_file" "$tmp_r2_pw"
  else
    printf '%s\n' "$r2_repo_pw" >"$tmp_r2_pw"
  fi
  chown root:restic "$tmp_r2_pw"
  chmod 0440 "$tmp_r2_pw"

  tmp_r2_env="$(mktemp "$secrets_dir/.r2-env.XXXXXX")"
  {
    printf 'AWS_ACCESS_KEY_ID=%s\n' "$r2_access_key"
    printf 'AWS_SECRET_ACCESS_KEY=%s\n' "$r2_secret_key"
    printf 'AWS_DEFAULT_REGION=auto\n'
  } >"$tmp_r2_env"
  chown root:restic "$tmp_r2_env"
  chmod 0440 "$tmp_r2_env"

  # Verify or initialize against R2 BEFORE committing the secret files so a
  # typo or bad token never leaves a broken config for the weekly timer.
  # Run restic as `restic` with env passed through the process environment
  # (never argv) so any source repo lock keeps restic:restic ownership.
  r2_err_file="$(mktemp "$secrets_dir/.r2-err.XXXXXX")"
  rc=0
  AWS_ACCESS_KEY_ID="$r2_access_key" \
    AWS_SECRET_ACCESS_KEY="$r2_secret_key" \
    AWS_DEFAULT_REGION="auto" \
    setpriv --reuid=restic --regid=restic --clear-groups -- \
      restic --no-cache --repository-file "$tmp_r2_repo" --password-file "$tmp_r2_pw" cat config --no-lock >/dev/null 2>"$r2_err_file" || rc=$?
  r2_err="$(cat "$r2_err_file")"
  rm -f -- "$r2_err_file"

  if [[ "$rc" -eq 10 ]]; then
    printf 'Initializing Cloudflare R2 restic repository with Orion chunker parameters...\n'
    AWS_ACCESS_KEY_ID="$r2_access_key" \
      AWS_SECRET_ACCESS_KEY="$r2_secret_key" \
      AWS_DEFAULT_REGION="auto" \
      setpriv --reuid=restic --regid=restic --clear-groups -- \
        restic --no-cache init --copy-chunker-params \
        --from-repo "$repo_dir" --from-password-file "$orion_pw_file" \
        --repository-file "$tmp_r2_repo" --password-file "$tmp_r2_pw"
  elif [[ "$rc" -ne 0 ]]; then
    printf 'host-setup-restic-server: R2 check failed (exit %d); credentials not saved:\n%s\n' "$rc" "$r2_err" >&2
    exit "$rc"
  fi

  mv -f -- "$tmp_r2_repo" "$r2_repo_file"
  tmp_r2_repo=""
  mv -f -- "$tmp_r2_pw" "$r2_pw_file"
  tmp_r2_pw=""
  mv -f -- "$tmp_r2_env" "$r2_env_file"
  tmp_r2_env=""

  printf '\nCloudflare R2 off-site restic copy is configured (weekly Sun 06:30).\n'
  printf 'Save the R2 repository URL, Access Key ID, Secret Access Key, and restic password to 1Password.\n'
  printf 'Run the first copy now with:\n'
  printf '  sudo systemctl start restic-copy-orion-to-r2.service\n'
  printf '  journalctl -u restic-copy-orion-to-r2.service -n 30\n'
  exit 0
fi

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
