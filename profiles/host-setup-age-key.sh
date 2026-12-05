# host-setup: Bootstrap or display this host's /etc/age/host.key identity
usage() {
  cat <<EOF
Usage: host-setup-age-key [--status] [--public-key]

Idempotently create $KEY_PATH (mode 0400 root:root) if missing and print its
age1... public key. Never overwrites an existing non-empty identity key.

Options:
  --status      Report key presence and public key (exits non-zero if missing)
  --public-key  Print only the age1... public key (exits non-zero if missing)
  -h, --help    Show this help and next agenix enrollment steps

Next steps after printing the public key:
  1. Add the host key and admin recovery key to hosts/$HOST_NAME/tailscale-agenix-rules.nix (and any other host agenix rules).
  2. Rekey/create hosts/$HOST_NAME/tailscale-cloudflare-dns.age (and any other host secrets) and wire dnsSecretEnrollment.
  3. Apply with nh os switch.
EOF
}

run_as_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

mode=""

set_mode() {
  local next_mode="$1" flag="$2"
  if [[ -n "$mode" && "$mode" != "$next_mode" ]]; then
    printf 'host-setup-age-key: %s cannot be combined with --%s\n' "$flag" "$mode" >&2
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
    --public-key)
      set_mode "public-key" "$1"
      shift
      ;;
    *)
      printf 'host-setup-age-key: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

mode="${mode:-setup}"

case "$mode" in
  status)
    if run_as_root test -d "$KEY_DIR"; then
      printf 'Identity directory: present (%s)\n' "$KEY_DIR"
    else
      printf 'Identity directory: missing (%s)\n' "$KEY_DIR"
    fi
    if run_as_root test -s "$KEY_PATH"; then
      pub_key="$(run_as_root age-keygen -y "$KEY_PATH")"
      printf 'Host identity key: present (%s)\n' "$KEY_PATH"
      printf 'Public key: %s\n' "$pub_key"
      exit 0
    fi
    printf 'Host identity key: missing (%s)\n' "$KEY_PATH"
    printf "Run 'host-setup-age-key' to generate it.\n"
    exit 1
    ;;
  public-key)
    if ! run_as_root test -s "$KEY_PATH"; then
      printf "host-setup-age-key: missing %s (run 'host-setup-age-key' first).\n" "$KEY_PATH" >&2
      exit 1
    fi
    run_as_root age-keygen -y "$KEY_PATH"
    ;;
  setup)
    run_as_root install -d -m 0700 -o root -g root "$KEY_DIR"
    if ! run_as_root test -s "$KEY_PATH"; then
      tmp_key=""
      trap '[[ -n "${tmp_key:-}" ]] && run_as_root rm -f -- "$tmp_key"' EXIT
      tmp_key="$(run_as_root mktemp "$KEY_DIR/.host.key.XXXXXX")"
      # shellcheck disable=SC2016
      run_as_root "$BASH" -euo pipefail -c '"$1" > "$2" 2>/dev/null' _ "$(command -v age-keygen)" "$tmp_key"
      run_as_root chmod 0400 "$tmp_key"
      run_as_root mv -n -- "$tmp_key" "$KEY_PATH"
      if ! run_as_root test -s "$KEY_PATH"; then
        printf 'host-setup-age-key: failed to create non-empty identity at %s\n' "$KEY_PATH" >&2
        exit 1
      fi
      if run_as_root test -e "$tmp_key"; then
        run_as_root rm -f -- "$tmp_key"
        printf 'Host age identity already exists at %s (keeping existing key).\n' "$KEY_PATH"
      else
        printf 'Created new host age identity at %s\n' "$KEY_PATH"
      fi
      tmp_key=""
      trap - EXIT
    else
      run_as_root chmod 0400 "$KEY_PATH"
      printf 'Host age identity already exists at %s (keeping existing key).\n' "$KEY_PATH"
    fi
    pub_key="$(run_as_root age-keygen -y "$KEY_PATH")"
    printf 'Public key: %s\n' "$pub_key"
    printf 'Next: update hosts/%s/tailscale-agenix-rules.nix (and any other host agenix rules) and rekey secrets before nh os switch.\n' "$HOST_NAME"
    ;;
esac
