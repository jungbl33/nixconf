# host-setup: Initialize Stalwart + Bulwark mail, NVMe/HDD stores, and SMTP2GO relay on Vega

usage() {
  cat <<'EOF'
Usage: host-setup-mail [--check | --status | --init | --setup-relay | --setup-r2]

Manage Vega's Stalwart 1.x + Bulwark 1.26.1 mail stack (NVMe RocksDB metadata,
2 TB HDD FileSystem blob store, inbound SMTP :25, outbound SMTP2GO relay).

Options:
  --check        Probe outbound SMTP2GO (587/465) and DNS/MX/SPF/DMARC for MAIL_DOMAIN
  --status       Show secrets, stores, systemd units, and active Stalwart config
  --init         Create secrets, restic repo, HDD FileSystem BlobStore, listeners, and TLS cert (root)
  --setup-relay  Configure or update the SMTP2GO outbound relay route and strategy (root)
  --setup-r2     Configure Cloudflare R2 credentials and initialize the off-site mail restic repo (root)
  -h, --help     Show this help message
EOF
}

mode=""
set_mode() {
  if [[ -n "$mode" ]]; then
    printf 'host-setup-mail: specify only one mode\n' >&2
    exit 2
  fi
  mode="$1"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --check)
      set_mode "check"
      shift
      ;;
    --status)
      set_mode "status"
      shift
      ;;
    --init)
      set_mode "init"
      shift
      ;;
    --setup-relay)
      set_mode "setup-relay"
      shift
      ;;
    --setup-r2)
      set_mode "setup-r2"
      shift
      ;;
    *)
      printf 'host-setup-mail: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$mode" ]]; then
  mode="status"
fi

secrets_dir="/var/lib/vega-mail-secrets"
stalwart_pw_file="${secrets_dir}/stalwart-admin-password"
bulwark_secret_file="${secrets_dir}/bulwark-session-secret"
mail_restic_pw_file="${secrets_dir}/mail-restic-password"
mail_repo="/srv/restic/vega-mail"
r2_secrets_dir="/var/lib/vega-restic-secrets"
r2_mail_repo_file="${r2_secrets_dir}/r2-mail-repository"
r2_mail_pw_file="${r2_secrets_dir}/r2-mail-password"
r2_env_file="${r2_secrets_dir}/r2-env"

stalwart_api() {
  local admin_pw="$1"
  shift
  STALWART_URL="http://127.0.0.1:8081" \
    STALWART_USER="admin" \
    STALWART_PASSWORD="$admin_pw" \
    stalwart-cli --no-color "$@"
}

wait_stalwart_ready() {
  local pid="${1:-}"
  local log_file="${2:-}"
  local _
  for _ in $(seq 1 60); do
    if [[ -n "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
      printf 'host-setup-mail: Stalwart exited before becoming ready:\n' >&2
      if [[ -n "$log_file" && -r "$log_file" ]]; then
        cat "$log_file" >&2
      fi
      return 1
    fi
    if curl -fsS http://127.0.0.1:8081/healthz/live >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done
  printf 'host-setup-mail: timed out waiting for Stalwart on http://127.0.0.1:8081\n' >&2
  if [[ -n "$log_file" && -r "$log_file" ]]; then
    cat "$log_file" >&2
  fi
  return 1
}

check_mail() {
  printf '=== 1. Outbound SMTP2GO relay probe (5s timeout, no mail sent) ===\n'
  python3 - <<'PY'
import socket, ssl

for host, port, use_tls in [
    ("mail.smtp2go.com", 587, False),
    ("mail.smtp2go.com", 465, True),
]:
    try:
        with socket.create_connection((host, port), timeout=5) as raw:
            raw.settimeout(5)
            if use_tls:
                ctx = ssl.create_default_context()
                with ctx.wrap_socket(raw, server_hostname=host) as sock:
                    banner = sock.recv(256).decode("utf-8", "replace").strip()
            else:
                banner = raw.recv(256).decode("utf-8", "replace").strip()
            print(f"OPEN    {host}:{port} -> {banner}")
    except Exception as exc:
        print(f"BLOCKED {host}:{port} -> {exc}")
PY

  printf '\n=== 2. DNS records for %s ===\n' "$MAIL_DOMAIN"
  python3 - "$MAIL_DOMAIN" <<'PY'
import json, sys, urllib.request

mail_domain = sys.argv[1]
def doh(name, rtype):
    url = f"https://cloudflare-dns.com/dns-query?name={name}&type={rtype}"
    req = urllib.request.Request(url, headers={"Accept": "application/dns-json"})
    with urllib.request.urlopen(req, timeout=5) as resp:
        data = json.load(resp)
    return [a.get("data") for a in data.get("Answer", [])]

queries = [
    (mail_domain, "A"),
    (mail_domain, "AAAA"),
    (mail_domain, "MX"),
    (mail_domain, "TXT"),
    (f"_dmarc.{mail_domain}", "TXT"),
]
for name, rtype in queries:
    try:
        print(f"{name} ({rtype}): {doh(name, rtype)}")
    except Exception as exc:
        print(f"{name} ({rtype}): ERR {exc}")
PY
}

check_status() {
  printf 'Mail domain: %s (public ports: %s, public webmail: %s)\n' \
    "$MAIL_DOMAIN" "$OPEN_PUBLIC_MAIL_PORTS" "$EXPOSE_BULWARK_PUBLICLY"
  printf 'Metadata DB (NVMe): %s\n' "$STALWART_DB_DIR"
  printf 'Blob store (HDD):   %s\n' "$STALWART_BLOB_DIR"

  local f
  for f in "$stalwart_pw_file" "$bulwark_secret_file" "$mail_restic_pw_file"; do
    if [[ "$(id -u)" -eq 0 ]]; then
      if [[ -s "$f" ]]; then
        printf 'Secret present: %s\n' "$f"
      else
        printf 'Secret missing: %s\n' "$f"
      fi
    elif [[ -e "$f" ]]; then
      printf 'Secret path exists (run with sudo to verify non-empty): %s\n' "$f"
    else
      printf 'Secret missing: %s\n' "$f"
    fi
  done

  if [[ -f "${mail_repo}/config" ]]; then
    printf 'Mail restic repo: initialized (%s)\n' "$mail_repo"
  else
    printf 'Mail restic repo: not initialized (%s)\n' "$mail_repo"
  fi

  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ -s "$r2_mail_repo_file" && -s "$r2_mail_pw_file" && -s "$r2_env_file" ]]; then
      printf 'Mail R2 off-site copy: configured (%s)\n' "$r2_mail_repo_file"
    else
      printf 'Mail R2 off-site copy: not configured (run --setup-r2)\n'
    fi
  fi

  local unit
  for unit in stalwart.service bulwark.service stalwart-admin-tailscale-serve.service bulwark-tailscale-serve.service caddy.service \
    restic-backups-vega-mail.timer restic-copy-vega-mail-to-r2.timer restic-backups-vega-mail-maintenance.timer; do
    if systemctl list-unit-files "$unit" --no-legend 2>/dev/null | grep -q .; then
      printf '%-40s %s\n' "$unit" "$(systemctl is-active "$unit" 2>/dev/null || true)"
    fi
  done

  if [[ "$(id -u)" -eq 0 ]] && [[ -s "$stalwart_pw_file" ]] && curl -fsS http://127.0.0.1:8081/healthz/live >/dev/null 2>&1; then
    local admin_pw=""
    admin_pw="$(tr -d '\r\n' <"$stalwart_pw_file")"
    printf '\n=== Active Stalwart storage, certificates, and outbound routing ===\n'
    stalwart_api "$admin_pw" get BlobStore singleton --json || true
    stalwart_api "$admin_pw" query Certificate --json || true
    stalwart_api "$admin_pw" query MtaRoute --json || true
    stalwart_api "$admin_pw" get MtaOutboundStrategy singleton --json || true
  fi
}

init_secrets() {
  if [[ "$(id -u)" -ne 0 ]]; then
    printf 'host-setup-mail: --init must be run as root (use sudo)\n' >&2
    exit 1
  fi
  if ! mountpoint -q /srv; then
    printf 'host-setup-mail: /srv is not mounted; refusing to initialize on root disk\n' >&2
    exit 1
  fi

  umask 0077
  install -d -m 0750 -o root -g root "$secrets_dir"
  install -d -m 0750 -o stalwart -g stalwart /var/lib/stalwart "$STALWART_DB_DIR"
  install -d -m 0750 -o stalwart -g stalwart /srv/stalwart "$STALWART_BLOB_DIR"
  install -d -m 0750 -o root -g root "$mail_repo"

  if [[ ! -s "$stalwart_pw_file" ]]; then
    openssl rand -base64 24 | tr -d '\n' >"$stalwart_pw_file"
    chown root:stalwart "$stalwart_pw_file"
    chmod 0640 "$stalwart_pw_file"
    printf 'Created Stalwart fallback admin password: %s\n' "$stalwart_pw_file"
  else
    printf 'Kept existing Stalwart fallback admin password: %s\n' "$stalwart_pw_file"
  fi

  if [[ ! -s "$bulwark_secret_file" ]]; then
    openssl rand -base64 32 | tr -d '\n' >"$bulwark_secret_file"
    chown root:bulwark "$bulwark_secret_file"
    chmod 0640 "$bulwark_secret_file"
    printf 'Created Bulwark session secret: %s\n' "$bulwark_secret_file"
  else
    printf 'Kept existing Bulwark session secret: %s\n' "$bulwark_secret_file"
  fi

  if [[ ! -s "$mail_restic_pw_file" ]]; then
    openssl rand -base64 32 | tr -d '\n' >"$mail_restic_pw_file"
    chown root:root "$mail_restic_pw_file"
    chmod 0600 "$mail_restic_pw_file"
    printf 'Created mail restic backup password: %s (save a copy in 1Password)\n' "$mail_restic_pw_file"
  else
    printf 'Kept existing mail restic backup password: %s\n' "$mail_restic_pw_file"
  fi

  if [[ ! -f "${mail_repo}/config" ]]; then
    restic -r "$mail_repo" --password-file "$mail_restic_pw_file" init
  fi

  local admin_pw=""
  admin_pw="$(tr -d '\r\n' <"$stalwart_pw_file")"

  # On a fresh RocksDB, pre-configure the HDD FileSystem BlobStore and
  # non-conflicting listeners in recovery mode before normal boot so no blobs
  # land in NVMe RocksDB and default ports never collide with atticd (:8080) or
  # Caddy (:443).
  if [[ ! -f "${STALWART_DB_DIR}/CURRENT" ]]; then
    printf 'Bootstrapping fresh Stalwart NVMe RocksDB, HDD BlobStore, and listeners...\n'
    systemctl stop stalwart.service 2>/dev/null || true
    local boot_pid=""
    local boot_log
    boot_log="$(mktemp /tmp/stalwart-init.XXXXXX.log)"
    cleanup_bootstrap() {
      if [[ -n "$boot_pid" ]] && kill -0 "$boot_pid" 2>/dev/null; then
        kill -TERM "$boot_pid" 2>/dev/null || true
        wait "$boot_pid" 2>/dev/null || true
      fi
      rm -f "$boot_log"
    }
    trap cleanup_bootstrap RETURN

    # exec stalwart directly (no wrapper fork) and bind lifetime to this shell;
    # SIGTERM is used instead of SIGINT because non-interactive shells ignore
    # SIGINT in backgrounded commands.
    setpriv --reuid=stalwart --regid=stalwart --init-groups --pdeathsig=TERM -- env \
      STALWART_PUBLIC_URL="$STALWART_PUBLIC_URL" \
      STALWART_RECOVERY_ADMIN="admin:${admin_pw}" \
      STALWART_RECOVERY_MODE=true \
      STALWART_RECOVERY_MODE_BIND=127.0.0.1 \
      STALWART_RECOVERY_MODE_PORT=8081 \
      stalwart --config="$STALWART_CONFIG_FILE" >"$boot_log" 2>&1 &
    boot_pid=$!

    wait_stalwart_ready "$boot_pid" "$boot_log"

    stalwart_api "$admin_pw" update BlobStore singleton --json \
      "{\"@type\":\"FileSystem\",\"path\":\"${STALWART_BLOB_DIR}\",\"depth\":2}" >/dev/null

    # Allow cross-origin JMAP requests from Bulwark when hosted on its own domain.
    stalwart_api "$admin_pw" update Http singleton --json '{"usePermissiveCors":true}' >/dev/null

    local payload
    for payload in \
      '{"name":"http","protocol":"http","bind":{"127.0.0.1:8081":true},"implicitTls":false}' \
      '{"name":"smtp","protocol":"smtp","bind":{"[::]:25":true},"implicitTls":false}' \
      '{"name":"submissions","protocol":"smtp","bind":{"[::]:465":true},"implicitTls":true}' \
      '{"name":"imaps","protocol":"imap","bind":{"[::]:993":true},"implicitTls":true}' \
      '{"name":"sieve","protocol":"manageSieve","bind":{"[::]:4190":true},"implicitTls":false}'; do
      stalwart_api "$admin_pw" create NetworkListener --json "$payload" >/dev/null
    done

    kill -TERM "$boot_pid"
    wait "$boot_pid" || true
    boot_pid=""
    printf 'Configured FileSystem BlobStore (%s, depth 2) and listeners (8081, 25, 465, 993, 4190).\n' \
      "$STALWART_BLOB_DIR"
  fi

  systemctl restart stalwart.service bulwark.service
  local ts_unit
  for ts_unit in stalwart-admin-tailscale-serve.service bulwark-tailscale-serve.service; do
    if systemctl list-unit-files "$ts_unit" --no-legend 2>/dev/null | grep -q .; then
      systemctl restart "$ts_unit"
    fi
  done

  # Register the shared ACME TLS certificate in Stalwart for STARTTLS (:25)
  # and implicit TLS (:465/:993), then restart so Stalwart loads it into its
  # TLS acceptor.
  if [[ "$OPEN_PUBLIC_MAIL_PORTS" == "true" ]]; then
    local cert_dir="/var/lib/acme/${MAIL_DOMAIN}"
    if [[ -r "${cert_dir}/fullchain.pem" && -r "${cert_dir}/key.pem" ]]; then
      wait_stalwart_ready
      local cert_present=""
      cert_present="$(
        stalwart_api "$admin_pw" query Certificate --json | grep -F "\"${MAIL_DOMAIN}\":true" || true
      )"
      if [[ -z "$cert_present" ]]; then
        stalwart_api "$admin_pw" create Certificate --json \
          "{\"certificate\":{\"@type\":\"File\",\"filePath\":\"${cert_dir}/fullchain.pem\"},\"privateKey\":{\"@type\":\"File\",\"filePath\":\"${cert_dir}/key.pem\"}}" >/dev/null
        systemctl restart stalwart.service
        wait_stalwart_ready
        printf 'Registered and loaded shared ACME TLS certificate in Stalwart (%s).\n' "$cert_dir"
      else
        printf 'Shared ACME TLS certificate already registered in Stalwart (%s).\n' "$cert_dir"
      fi
    fi
  fi

  printf '\nInitialized. Next steps:\n'
  printf '  - Read fallback admin password: sudo cat %s && echo\n' "$stalwart_pw_file"
  printf '  - Configure outbound SMTP2GO relay: sudo host-setup-mail --setup-relay\n'
  printf '  - Open Stalwart Admin UI: %s/admin\n' "$STALWART_PUBLIC_URL"
  if [[ "$EXPOSE_BULWARK_PUBLICLY" == "true" ]]; then
    printf '  - Open Bulwark Webmail: https://%s\n' "$WEBMAIL_DOMAIN"
  else
    printf '  - Open Bulwark Webmail (Tailscale only): https://vega.tail40b338.ts.net:3000\n'
  fi
}

setup_relay() {
  if [[ "$(id -u)" -ne 0 ]]; then
    printf 'host-setup-mail: --setup-relay must be run as root (use sudo)\n' >&2
    exit 1
  fi
  if [[ ! -s "$stalwart_pw_file" ]]; then
    printf 'host-setup-mail: missing %s; run sudo host-setup-mail --init first\n' "$stalwart_pw_file" >&2
    exit 1
  fi
  if ! curl -fsS http://127.0.0.1:8081/healthz/live >/dev/null 2>&1; then
    printf 'host-setup-mail: Stalwart is not responding on http://127.0.0.1:8081; start stalwart.service first\n' >&2
    exit 1
  fi

  local admin_pw=""
  admin_pw="$(tr -d '\r\n' <"$stalwart_pw_file")"

  local relay_host relay_port relay_user relay_pass
  read -r -p 'SMTP2GO relay host [mail.smtp2go.com]: ' relay_host
  relay_host="${relay_host:-mail.smtp2go.com}"
  read -r -p 'SMTP2GO relay port [587 for STARTTLS, 465 for implicit TLS]: ' relay_port
  relay_port="${relay_port:-587}"
  if ! [[ "$relay_port" =~ ^[0-9]+$ ]] || ((relay_port < 1 || relay_port > 65535)); then
    printf 'host-setup-mail: invalid port: %s\n' "$relay_port" >&2
    exit 1
  fi
  read -r -p 'SMTP2GO SMTP username: ' relay_user
  if [[ -z "$relay_user" ]]; then
    printf 'host-setup-mail: SMTP username cannot be empty\n' >&2
    exit 1
  fi
  read -r -s -p 'SMTP2GO SMTP password: ' relay_pass
  printf '\n'
  if [[ -z "$relay_pass" ]]; then
    printf 'host-setup-mail: SMTP password cannot be empty\n' >&2
    exit 1
  fi

  local existing_id=""
  existing_id="$(
    stalwart_api "$admin_pw" query MtaRoute --json | python3 -c '
import json, sys
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    obj = json.loads(line)
    if obj.get("name") == "smtp2go":
        print(obj["id"])
        break
'
  )"

  # Build JSON via stdin (`python3 -c`) so SMTP2GO credentials never appear in
  # argv, env, or disk. `name` is create-only in Stalwart's MtaRoute schema.
  local py_build_relay='
import json, sys
host = sys.argv[1]
port = int(sys.argv[2])
include_name = sys.argv[3] == "1"
user = sys.stdin.readline().rstrip("\r\n")
secret = sys.stdin.readline().rstrip("\r\n")
payload = {
    "@type": "Relay",
    "description": "SMTP2GO outbound relay",
    "host": host,
    "port": port,
    "protocol": "smtp",
    "implicitTls": port == 465,
    "allowInvalidCerts": False,
    "auth": {
        "@type": "Basic",
        "username": user,
        "secret": {"@type": "Value", "secret": secret},
    },
}
if include_name:
    payload["name"] = "smtp2go"
json.dump(payload, sys.stdout)
'
  if [[ -n "$existing_id" ]]; then
    printf '%s\n%s\n' "$relay_user" "$relay_pass" \
      | python3 -c "$py_build_relay" "$relay_host" "$relay_port" 0 \
      | stalwart_api "$admin_pw" update MtaRoute "$existing_id" --stdin >/dev/null
    printf 'Updated MtaRoute smtp2go (%s) -> %s:%s\n' "$existing_id" "$relay_host" "$relay_port"
  else
    printf '%s\n%s\n' "$relay_user" "$relay_pass" \
      | python3 -c "$py_build_relay" "$relay_host" "$relay_port" 1 \
      | stalwart_api "$admin_pw" create MtaRoute --stdin >/dev/null
    printf 'Created MtaRoute smtp2go -> %s:%s\n' "$relay_host" "$relay_port"
  fi

  stalwart_api "$admin_pw" update MtaOutboundStrategy singleton --json \
    '{"route":{"match":{"0":{"if":"is_local_domain(rcpt_domain)","then":"'\''local'\''"}},"else":"'\''smtp2go'\''"}}' >/dev/null

  printf 'Updated MtaOutboundStrategy: local domains -> local, all remote mail -> smtp2go.\n'
}

setup_r2() {
  if [[ "$(id -u)" -ne 0 ]]; then
    printf 'host-setup-mail: --setup-r2 must be run as root (use sudo)\n' >&2
    exit 1
  fi
  if [[ ! -f "${mail_repo}/config" || ! -s "$mail_restic_pw_file" ]]; then
    printf 'host-setup-mail: local mail restic repo (%s) and %s must exist before --setup-r2\n' \
      "$mail_repo" "$mail_restic_pw_file" >&2
    exit 1
  fi

  umask 0077
  install -d -m 0750 -o root -g restic "$r2_secrets_dir"

  local r2_repo_url="" r2_access_key="" r2_secret_key="" r2_region="auto"
  local write_r2_env=false
  if [[ -s "$r2_env_file" ]]; then
    local k v
    while IFS='=' read -r k v; do
      case "$k" in
        AWS_ACCESS_KEY_ID) r2_access_key="$v" ;;
        AWS_SECRET_ACCESS_KEY) r2_secret_key="$v" ;;
        AWS_DEFAULT_REGION) r2_region="$v" ;;
      esac
    done <"$r2_env_file"
    printf 'Reusing existing Cloudflare R2 API credentials from %s\n' "$r2_env_file"
  fi

  printf 'Enter Cloudflare R2 mail restic URL (e.g. s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/vega-mail): ' >&2
  IFS= read -r r2_repo_url
  if [[ ! "$r2_repo_url" =~ ^s3:https://[^[:space:]]+$ ]]; then
    printf 'host-setup-mail: R2 repository URL must match s3:https://... without whitespace\n' >&2
    exit 1
  fi

  if [[ -z "$r2_access_key" || -z "$r2_secret_key" ]]; then
    write_r2_env=true
    printf 'Enter Cloudflare R2 Access Key ID: ' >&2
    IFS= read -r r2_access_key
    if [[ -z "$r2_access_key" || "$r2_access_key" =~ [[:space:]\"\'\\] ]]; then
      printf 'host-setup-mail: invalid R2 Access Key ID\n' >&2
      exit 1
    fi
    printf 'Enter Cloudflare R2 Secret Access Key: ' >&2
    IFS= read -rs r2_secret_key
    printf '\n' >&2
    if [[ -z "$r2_secret_key" || "$r2_secret_key" =~ [[:space:]\"\'\\] ]]; then
      printf 'host-setup-mail: invalid R2 Secret Access Key\n' >&2
      exit 1
    fi
  fi

  local tmp_repo="" tmp_pw="" tmp_env="" err_file=""
  cleanup_r2() {
    rm -f -- "${tmp_repo:-}" "${tmp_pw:-}" "${tmp_env:-}" "${err_file:-}"
  }
  trap cleanup_r2 RETURN

  tmp_repo="$(mktemp "${r2_secrets_dir}/.r2-mail-repository.XXXXXX")"
  printf '%s\n' "$r2_repo_url" >"$tmp_repo"
  chown root:root "$tmp_repo"
  chmod 0600 "$tmp_repo"

  tmp_pw="$(mktemp "${r2_secrets_dir}/.r2-mail-password.XXXXXX")"
  cp -- "$mail_restic_pw_file" "$tmp_pw"
  chown root:root "$tmp_pw"
  chmod 0600 "$tmp_pw"

  if [[ "$write_r2_env" == "true" ]]; then
    tmp_env="$(mktemp "${r2_secrets_dir}/.r2-env.XXXXXX")"
    {
      printf 'AWS_ACCESS_KEY_ID=%s\n' "$r2_access_key"
      printf 'AWS_SECRET_ACCESS_KEY=%s\n' "$r2_secret_key"
      printf 'AWS_DEFAULT_REGION=%s\n' "$r2_region"
    } >"$tmp_env"
    chown root:restic "$tmp_env"
    chmod 0440 "$tmp_env"
  fi

  err_file="$(mktemp "${r2_secrets_dir}/.r2-mail-err.XXXXXX")"
  local rc=0
  AWS_ACCESS_KEY_ID="$r2_access_key" \
    AWS_SECRET_ACCESS_KEY="$r2_secret_key" \
    AWS_DEFAULT_REGION="$r2_region" \
    restic --no-cache --repository-file "$tmp_repo" --password-file "$tmp_pw" cat config --no-lock >/dev/null 2>"$err_file" || rc=$?
  local r2_err=""
  r2_err="$(cat "$err_file")"
  rm -f -- "$err_file"
  err_file=""

  if [[ "$rc" -eq 10 ]]; then
    printf 'Initializing Cloudflare R2 mail restic repository with matching chunker parameters...\n'
    AWS_ACCESS_KEY_ID="$r2_access_key" \
      AWS_SECRET_ACCESS_KEY="$r2_secret_key" \
      AWS_DEFAULT_REGION="$r2_region" \
      restic --no-cache init --copy-chunker-params \
      --from-repo "$mail_repo" --from-password-file "$mail_restic_pw_file" \
      --repository-file "$tmp_repo" --password-file "$tmp_pw"
  elif [[ "$rc" -ne 0 ]]; then
    printf 'host-setup-mail: R2 check failed (exit %d); credentials not saved:\n%s\n' "$rc" "$r2_err" >&2
    return "$rc"
  fi

  mv -f -- "$tmp_repo" "$r2_mail_repo_file"
  tmp_repo=""
  mv -f -- "$tmp_pw" "$r2_mail_pw_file"
  tmp_pw=""
  if [[ "$write_r2_env" == "true" ]]; then
    mv -f -- "$tmp_env" "$r2_env_file"
    tmp_env=""
  fi

  printf '\nCloudflare R2 off-site mail restic copy is configured (daily 04:00 KST, reuses mail-restic-password).\n'
  printf 'Run the first copy now with:\n'
  printf '  sudo systemctl start restic-copy-vega-mail-to-r2.service\n'
}

case "$mode" in
  check) check_mail ;;
  status) check_status ;;
  init) init_secrets ;;
  setup-relay) setup_relay ;;
  setup-r2) setup_r2 ;;
esac
