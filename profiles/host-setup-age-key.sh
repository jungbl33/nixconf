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

age_keygen_bin="$(command -v age-keygen)"

is_classic_age_recipient() {
  [[ "$1" =~ ^age1[02-9ac-hj-np-z]{58}$ ]]
}

check_compatible_recipient() {
  local key="$1"
  if ! is_classic_age_recipient "$key"; then
    printf 'host-setup-age-key: %s uses an incompatible age recipient (%s); the shared classic recovery policy requires a classic X25519 key (generated with age-keygen -pq=false). Existing key left untouched.\n' "$KEY_PATH" "$key" >&2
    return 1
  fi
}

probe_paths() {
  # Inspect directory, key type, and public key derivation in one root call so
  # sudo failure is never misreported as a missing or corrupt key.
  # shellcheck disable=SC2016
  if ! run_as_root "$BASH" -euo pipefail -c '
    age_keygen="$1"
    key_dir="$2"
    key_path="$3"
    if [[ -L "$key_dir" ]]; then
      printf "symlink\ninvalid-directory\n\n\nend\n"
      exit 0
    fi
    dir_state="missing"
    if [[ -d "$key_dir" ]]; then
      dir_state="present"
    fi
    pub_key=""
    key_detail=""
    if [[ -L "$key_path" ]]; then
      key_state="symlink"
    elif [[ ! -e "$key_path" ]]; then
      key_state="missing"
    elif [[ ! -f "$key_path" ]]; then
      key_state="non-regular"
    elif [[ -s "$key_path" ]]; then
      if pub_key="$("$age_keygen" -y "$key_path" 2>&1)"; then
        key_state="present"
      else
        key_state="corrupt"
        key_detail="${pub_key//$'\''\n'\''/ }"
        pub_key=""
      fi
    else
      key_state="empty"
    fi
    printf "%s\n%s\n%s\n%s\nend\n" "$dir_state" "$key_state" "$pub_key" "$key_detail"
  ' _ "$age_keygen_bin" "$KEY_DIR" "$KEY_PATH"; then
    printf 'host-setup-age-key: failed to inspect %s as root (sudo cancelled or unavailable).\n' "$KEY_PATH" >&2
    return 1
  fi
}

read_probe_paths() {
  local probe_out="" sentinel=""
  probe_out="$(probe_paths)" || return 1
  dir_state=""
  key_state=""
  pub_key=""
  key_detail=""
  if ! {
    IFS= read -r dir_state
    IFS= read -r key_state
    IFS= read -r pub_key
    IFS= read -r key_detail
    IFS= read -r sentinel
  } <<<"$probe_out" || [[ "$sentinel" != "end" ]]; then
    printf 'host-setup-age-key: incomplete root probe output for %s.\n' "$KEY_PATH" >&2
    return 1
  fi
  case "$dir_state" in
    present|missing|symlink) ;;
    *)
      printf 'host-setup-age-key: invalid root probe directory state: %s\n' "$dir_state" >&2
      return 1
      ;;
  esac
  case "$key_state" in
    present|missing|empty|corrupt|symlink|non-regular|invalid-directory) ;;
    *)
      printf 'host-setup-age-key: invalid root probe key state: %s\n' "$key_state" >&2
      return 1
      ;;
  esac
}

case "$mode" in
  status)
    read_probe_paths || exit 1
    if [[ "$dir_state" == "symlink" ]]; then
      printf 'Identity directory: invalid (%s is a symlink)\n' "$KEY_DIR" >&2
      exit 1
    elif [[ "$dir_state" == "present" ]]; then
      printf 'Identity directory: present (%s)\n' "$KEY_DIR"
    else
      printf 'Identity directory: missing (%s)\n' "$KEY_DIR"
    fi
    case "$key_state" in
      present)
        printf 'Host identity key: present (%s)\n' "$KEY_PATH"
        printf 'Public key: %s\n' "$pub_key"
        check_compatible_recipient "$pub_key" || exit 1
        exit 0
        ;;
      corrupt)
        printf 'Host identity key: corrupt (%s: %s)\n' "$KEY_PATH" "$key_detail" >&2
        exit 1
        ;;
      symlink|non-regular)
        printf 'Host identity key: invalid (%s is a %s, expected regular file)\n' "$KEY_PATH" "$key_state" >&2
        exit 1
        ;;
      empty)
        printf 'Host identity key: empty (%s)\n' "$KEY_PATH"
        printf "Run 'host-setup-age-key' to replace the empty file with a new identity.\n"
        exit 1
        ;;
      *)
        printf 'Host identity key: missing (%s)\n' "$KEY_PATH"
        printf "Run 'host-setup-age-key' to generate it.\n"
        exit 1
        ;;
    esac
    ;;
  public-key)
    read_probe_paths || exit 1
    case "$key_state" in
      present)
        check_compatible_recipient "$pub_key" || exit 1
        printf '%s\n' "$pub_key"
        exit 0
        ;;
      corrupt)
        printf 'host-setup-age-key: %s is corrupt (%s)\n' "$KEY_PATH" "$key_detail" >&2
        exit 1
        ;;
      invalid-directory)
        printf 'host-setup-age-key: %s is a symlink (expected regular identity directory).\n' "$KEY_DIR" >&2
        exit 1
        ;;
      symlink|non-regular)
        printf 'host-setup-age-key: %s is a %s (expected regular file).\n' "$KEY_PATH" "$key_state" >&2
        exit 1
        ;;
      *)
        printf "host-setup-age-key: %s is %s (run 'host-setup-age-key' first).\n" "$KEY_PATH" "$key_state" >&2
        exit 1
        ;;
    esac
    ;;
  setup)
    install_bin="$(command -v install)"
    flock_bin="$(command -v flock)"
    # Ensure $KEY_DIR exists, check, atomically generate if missing or empty,
    # enforce 0400, and derive the public key in one root call without
    # clobbering a concurrent non-empty key.
    # shellcheck disable=SC2016
    setup_out="$(run_as_root "$BASH" -euo pipefail -c '
      umask 0077
      install_bin="$1"
      age_keygen="$2"
      key_dir="$3"
      key_path="$4"
      flock_bin="$5"
      if [[ -L "$key_dir" ]]; then
        printf "host-setup-age-key: refusing symlink identity directory %s.\n" "$key_dir" >&2
        exit 1
      fi
      "$install_bin" -d -m 0700 -o root -g root "$key_dir"
      # The root-owned directory stays in place even when an empty key is removed.
      exec 9<"$key_dir"
      "$flock_bin" -x 9
      if [[ -L "$key_path" ]]; then
        printf "host-setup-age-key: refusing to touch %s (symlink is not a regular file).\n" "$key_path" >&2
        exit 1
      fi
      if [[ -e "$key_path" && ! -f "$key_path" ]]; then
        printf "host-setup-age-key: refusing to touch %s (non-regular is not a regular file).\n" "$key_path" >&2
        exit 1
      fi
      if [[ -f "$key_path" && -s "$key_path" ]]; then
        chmod 0400 "$key_path"
        install_state="kept"
      else
        tmp_key=""
        tmp_err=""
        trap '\''rm -f -- "$tmp_key" "$tmp_err"'\'' EXIT
        tmp_key="$(mktemp "$key_dir/.host.key.XXXXXX")"
        tmp_err="$(mktemp "$key_dir/.host.key.err.XXXXXX")"
        # age 1.4+ defaults to hybrid PQ keys, which cannot be mixed with classic
        # X25519 recovery recipients in one ciphertext.
        if ! "$age_keygen" -pq=false > "$tmp_key" 2>"$tmp_err"; then
          cat "$tmp_err" >&2
          exit 1
        fi
        rm -f -- "$tmp_err"
        tmp_err=""
        chmod 0400 "$tmp_key"
        if [[ -L "$key_path" ]] || { [[ -e "$key_path" ]] && [[ ! -f "$key_path" ]]; }; then
          printf "host-setup-age-key: refusing to touch %s (target is not a regular file).\n" "$key_path" >&2
          exit 1
        fi
        if [[ -f "$key_path" && ! -s "$key_path" ]]; then
          rm -f -- "$key_path"
        fi
        ln_err=""
        if ln_err="$(ln -T -- "$tmp_key" "$key_path" 2>&1)"; then
          rm -f -- "$tmp_key"
          tmp_key=""
          install_state="created"
        else
          rm -f -- "$tmp_key"
          tmp_key=""
          if [[ ! -e "$key_path" && ! -L "$key_path" ]]; then
            printf "host-setup-age-key: failed to install %s: %s\n" "$key_path" "${ln_err:-ln failed}" >&2
            exit 1
          fi
          if [[ -L "$key_path" || ! -f "$key_path" ]]; then
            printf "host-setup-age-key: refusing to touch %s (target is not a regular file).\n" "$key_path" >&2
            exit 1
          fi
          chmod 0400 "$key_path"
          install_state="kept"
        fi
        trap - EXIT
      fi
      pub_key="$("$age_keygen" -y "$key_path")"
      printf "%s %s\n" "$install_state" "$pub_key"
    ' _ "$install_bin" "$age_keygen_bin" "$KEY_DIR" "$KEY_PATH" "$flock_bin")"
    read -r install_state pub_key <<<"$setup_out"
    if [[ "$install_state" == "created" ]]; then
      printf 'Created new host age identity at %s\n' "$KEY_PATH"
    else
      printf 'Host age identity already exists at %s (keeping existing key).\n' "$KEY_PATH"
    fi
    printf 'Public key: %s\n' "$pub_key"
    check_compatible_recipient "$pub_key" || exit 1
    printf 'Next: update hosts/%s/tailscale-agenix-rules.nix (and any other host agenix rules) and rekey secrets before nh os switch.\n' "$HOST_NAME"
    ;;
esac
