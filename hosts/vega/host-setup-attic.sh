# host-setup: Initialize Vega's Tailscale-only Attic binary cache and morning-builder push token

usage() {
  cat <<'EOF'
Usage: host-setup-attic [--status] [--rotate-builder-token]

Initialize Vega's Tailscale-only Attic binary cache (/srv/attic/storage,
cache name: nixconf) and mint the local push token used by vega-morning-build.

Options:
  --status                Check Attic service, cache endpoint, public key, and builder config
  --rotate-builder-token  Re-mint vega-morning-build's Attic push token
  -h, --help              Show this help message
EOF
}

mode="setup"
rotate_token=false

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
    --rotate-builder-token)
      rotate_token=true
      shift
      ;;
    *)
      printf 'host-setup-attic: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && "$rotate_token" == "true" ]]; then
  printf 'host-setup-attic: --status cannot be combined with --rotate-builder-token\n' >&2
  exit 2
fi

env_file="/var/lib/atticd-secrets/atticd.env"
builder_dir="/var/lib/vega-morning-build"
builder_xdg="$builder_dir/xdg"
builder_cfg="$builder_xdg/attic/config.toml"
pubkey_file="$builder_dir/cache-pubkey"
cache_name="nixconf"
local_endpoint="http://127.0.0.1:8080"

check_status() {
  local ok=0
  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ -s "$env_file" ]]; then
      printf 'Attic JWT secret: present (%s)\n' "$env_file"
    else
      printf 'Attic JWT secret: missing (%s)\n' "$env_file"
      ok=1
    fi
  fi

  if systemctl is-active --quiet atticd.service; then
    printf 'atticd.service:   active\n'
  else
    printf 'atticd.service:   inactive\n'
    ok=1
  fi

  if curl -fsS --max-time 3 "$local_endpoint/$cache_name/nix-cache-info" >/dev/null 2>&1; then
    printf 'Cache endpoint:   reachable (%s/%s)\n' "$local_endpoint" "$cache_name"
  else
    printf 'Cache endpoint:   unreachable (%s/%s)\n' "$local_endpoint" "$cache_name"
    ok=1
  fi

  if [[ -s "$pubkey_file" ]]; then
    printf 'Cache public key: %s\n' "$(cat "$pubkey_file")"
  else
    printf 'Cache public key: missing (%s)\n' "$pubkey_file"
    ok=1
  fi

  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ -s "$builder_cfg" ]]; then
      printf 'Builder config:   present (%s)\n' "$builder_cfg"
    else
      printf 'Builder config:   missing (%s)\n' "$builder_cfg"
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
  if [[ "$rotate_token" == "true" ]]; then
    exec sudo "$0" --rotate-builder-token
  else
    exec sudo "$0"
  fi
fi

umask 077

install -d -m 0700 -o root -g root /var/lib/atticd-secrets
install -d -m 0755 -o root -g root "$builder_dir"
install -d -m 0700 -o root -g root "$builder_xdg"

tmp_env=""
tmp_xdg=""
cleanup() {
  rm -rf -- "${tmp_xdg:-}" "${tmp_env:-}"
}
trap cleanup EXIT

if [[ ! -s "$env_file" ]]; then
  printf 'Generating Attic RS256 JWT secret at %s...\n' "$env_file"
  tmp_env="$(mktemp /var/lib/atticd-secrets/.atticd.env.XXXXXX)"
  secret_b64="$(openssl genrsa -traditional 4096 2>/dev/null | base64 -w0)"
  printf 'ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=%s\n' "$secret_b64" >"$tmp_env"
  chmod 0400 "$tmp_env"
  mv -f -- "$tmp_env" "$env_file"
  tmp_env=""
fi

systemctl start atticd.service

ready=0
for _ in $(seq 1 30); do
  if curl -s --max-time 2 -o /dev/null "$local_endpoint/"; then
    ready=1
    break
  fi
  sleep 0.5
done

if [[ "$ready" -ne 1 ]]; then
  printf 'host-setup-attic: atticd did not respond on %s\n' "$local_endpoint" >&2
  exit 1
fi

tmp_xdg="$(mktemp -d /tmp/host-setup-attic.XXXXXX)"

bootstrap_token="$(
  cd / && atticd-atticadm make-token \
    --sub "host-setup-attic" \
    --validity "15m" \
    --create-cache "$cache_name" \
    --configure-cache "$cache_name" \
    --configure-cache-retention "$cache_name" \
    --pull "$cache_name" \
    --push "$cache_name" \
    | tr -d '\r\n'
)"

XDG_CONFIG_HOME="$tmp_xdg" attic login vega "$local_endpoint" "$bootstrap_token" >/dev/null

if ! XDG_CONFIG_HOME="$tmp_xdg" attic cache info "vega:$cache_name" >/dev/null 2>&1; then
  XDG_CONFIG_HOME="$tmp_xdg" attic cache create "vega:$cache_name" \
    --public \
    --upstream-cache-key-name "cache.nixos.org-1" \
    --upstream-cache-key-name "niks3.numtide.com-1" \
    --upstream-cache-key-name "noctalia.cachix.org-1"
else
  XDG_CONFIG_HOME="$tmp_xdg" attic cache configure "vega:$cache_name" \
    --public \
    --upstream-cache-key-name "cache.nixos.org-1" \
    --upstream-cache-key-name "niks3.numtide.com-1" \
    --upstream-cache-key-name "noctalia.cachix.org-1"
fi

cache_info="$(XDG_CONFIG_HOME="$tmp_xdg" attic cache info "vega:$cache_name" 2>&1)"
pubkey="$(
  printf '%s\n' "$cache_info" \
    | sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' \
    | sed -n 's/^[[:space:]]*Public Key:[[:space:]]*//p' \
    | head -n 1
)"
if [[ -z "$pubkey" ]]; then
  printf 'host-setup-attic: failed to extract Public Key from attic cache info\n' >&2
  printf '%s\n' "$cache_info" >&2
  exit 1
fi

printf '%s\n' "$pubkey" >"$pubkey_file"
chmod 0644 "$pubkey_file"

if [[ ! -s "$builder_cfg" || "$rotate_token" == "true" ]]; then
  builder_token="$(
    cd / && atticd-atticadm make-token \
      --sub "vega-morning-build" \
      --validity "5y" \
      --pull "$cache_name" \
      --push "$cache_name" \
      | tr -d '\r\n'
  )"
  XDG_CONFIG_HOME="$builder_xdg" attic login vega "$local_endpoint" "$builder_token" >/dev/null
  chmod 0600 "$builder_cfg"
fi

printf '\nVega Attic cache is ready.\n'
printf '  Substituter URL:  http://vega:8080/%s\n' "$cache_name"
printf '  Public Key:       %s\n' "$pubkey"
printf '  Builder config:   %s\n' "$builder_cfg"
