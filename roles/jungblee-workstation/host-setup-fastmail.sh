# host-setup: Encrypt and verify agenix Fastmail JMAP tokens for workstations
usage() {
  cat <<EOF
Usage: host-setup-fastmail [--status] [--force] [--notify-only | --mail-only]
       host-setup-fastmail --rekey [-i|--identity <path>]

Encrypt or verify the agenix-backed Fastmail JMAP API tokens for workstations
($HOST_NAME, enrolled in build: $HOST_ENROLLED).

Options:
  --status            Check host enrollment, repo .age files, and runtime decrypted tokens
  --force             Re-prompt and overwrite existing .age files
  --notify-only       Encrypt only fastmail-jmap-notify.age (Mail read-only scope)
  --mail-only         Encrypt only fastmail-jmap-mail.age (Mail + Submission scope)
  --rekey             Re-encrypt existing .age files to current fastmail-enrollment.nix keys
  -i, --identity KEY  Identity key path for --rekey (defaults to /etc/age/host.key via sudo)
  -h, --help          Show this help and post-setup steps

Token scopes (Fastmail -> Settings -> Privacy & Security -> Integrations -> API tokens):
  1. fastmail-jmap-notify.age  Mail (read-only) -> decrypted to $NOTIFY_SECRET_PATH
  2. fastmail-jmap-mail.age    Mail + Submission -> decrypted to $MAIL_SECRET_PATH

After encrypting or rekeying:
  nh os switch
  # Also disable in-app desktop notifications in Fastmail Desktop so Noctalia stays the single owner.
EOF
}

run_as_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

tmp_dir=""
cleanup() {
  if [[ -n "${tmp_dir:-}" ]]; then
    rm -rf -- "$tmp_dir"
  fi
}
trap cleanup EXIT

mode="setup"
force=false
scope="both"
identity_path=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --status)
      if [[ "$mode" == "rekey" ]]; then
        printf 'host-setup-fastmail: --status and --rekey cannot be combined\n' >&2
        exit 2
      fi
      mode="status"
      shift
      ;;
    --rekey)
      if [[ "$mode" == "status" ]]; then
        printf 'host-setup-fastmail: --status and --rekey cannot be combined\n' >&2
        exit 2
      fi
      mode="rekey"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    --notify-only)
      if [[ "$scope" == "mail" ]]; then
        printf 'host-setup-fastmail: --notify-only and --mail-only cannot be combined\n' >&2
        exit 2
      fi
      scope="notify"
      shift
      ;;
    --mail-only)
      if [[ "$scope" == "notify" ]]; then
        printf 'host-setup-fastmail: --notify-only and --mail-only cannot be combined\n' >&2
        exit 2
      fi
      scope="mail"
      shift
      ;;
    -i|--identity)
      if [[ $# -lt 2 ]]; then
        printf 'host-setup-fastmail: missing value for %s\n' "$1" >&2
        exit 2
      fi
      identity_path="$2"
      shift 2
      ;;
    *)
      printf 'host-setup-fastmail: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -n "$identity_path" && "$mode" != "rekey" ]]; then
  printf 'host-setup-fastmail: -i/--identity is only valid with --rekey\n' >&2
  exit 2
fi
if [[ "$mode" == "rekey" && "$scope" != "both" ]]; then
  printf 'host-setup-fastmail: --rekey cannot be combined with --notify-only or --mail-only\n' >&2
  exit 2
fi
if [[ "$mode" == "status" && ( "$force" == "true" || "$scope" != "both" ) ]]; then
  printf 'host-setup-fastmail: --status cannot be combined with --force, --notify-only, or --mail-only\n' >&2
  exit 2
fi

flake_dir_raw="${NH_FLAKE:-$DEFAULT_FLAKE_DIR}"
flake_dir="$flake_dir_raw"
if [[ -d "$flake_dir_raw" ]]; then
  flake_dir="$(cd "$flake_dir_raw" && pwd -P)"
fi
rules_dir="$flake_dir/roles/jungblee-workstation"
rules_file="$rules_dir/fastmail-agenix-rules.nix"
enrollment_file="$rules_dir/fastmail-enrollment.nix"
notify_age="$rules_dir/fastmail-jmap-notify.age"
mail_age="$rules_dir/fastmail-jmap-mail.age"

host_enrolled_in_repo() {
  if [[ ! -f "$enrollment_file" ]] || ! command -v nix-instantiate >/dev/null 2>&1; then
    return 1
  fi
  local hosts_json=""
  if ! hosts_json="$(nix-instantiate --json --eval --strict --argstr file "$enrollment_file" -E '{ file }: builtins.attrNames (import (/. + file)).hosts' 2>/dev/null)"; then
    return 1
  fi
  jq -e --arg host "$HOST_NAME" 'index($host) != null' >/dev/null 2>&1 <<<"$hosts_json"
}

if [[ "$mode" == "status" ]]; then
  live_enrolled="$HOST_ENROLLED"
  if [[ -f "$enrollment_file" ]] && command -v nix-instantiate >/dev/null 2>&1; then
    if host_enrolled_in_repo; then
      live_enrolled="true"
    else
      live_enrolled="false"
    fi
  fi

  notify_age_state="missing"
  [[ -s "$notify_age" ]] && notify_age_state="present ($notify_age)"
  mail_age_state="missing"
  [[ -s "$mail_age" ]] && mail_age_state="present ($mail_age)"
  [[ -d "$rules_dir" ]] || {
    notify_age_state="unknown (repo dir absent: $rules_dir)"
    mail_age_state="unknown (repo dir absent: $rules_dir)"
  }

  notify_runtime="missing ($NOTIFY_SECRET_PATH)"
  notify_ok=false
  if [[ -r "$NOTIFY_SECRET_PATH" && -s "$NOTIFY_SECRET_PATH" ]]; then
    notify_runtime="present ($NOTIFY_SECRET_PATH)"
    notify_ok=true
  fi

  mail_runtime="missing ($MAIL_SECRET_PATH)"
  mail_ok=false
  if [[ -r "$MAIL_SECRET_PATH" && -s "$MAIL_SECRET_PATH" ]]; then
    mail_runtime="present ($MAIL_SECRET_PATH)"
    mail_ok=true
  fi

  printf 'Host: %s (enrolled in build: %s, repo enrollment: %s)\n' "$HOST_NAME" "$HOST_ENROLLED" "$live_enrolled"
  printf 'Repo secret fastmail-jmap-notify.age: %s\n' "$notify_age_state"
  printf 'Repo secret fastmail-jmap-mail.age:   %s\n' "$mail_age_state"
  printf 'Runtime notify token: %s\n' "$notify_runtime"
  printf 'Runtime mail token:   %s\n' "$mail_runtime"

  if [[ "$notify_ok" == "true" && "$mail_ok" == "true" ]]; then
    exit 0
  fi

  if [[ "$live_enrolled" != "true" ]]; then
    printf "\nNext: run 'host-setup age-key' on %s, add '%s = \"age1...\";' to %s, then rekey and nh os switch.\n" \
      "$HOST_NAME" "$HOST_NAME" "$enrollment_file"
  elif [[ ! -s "$notify_age" || ! -s "$mail_age" ]]; then
    printf "\nNext: run 'host-setup fastmail' to encrypt both tokens, then 'nh os switch'.\n"
  else
    printf "\nNext: run 'nh os switch' to decrypt both tokens to %s and %s.\n" \
      "$NOTIFY_SECRET_PATH" "$MAIL_SECRET_PATH"
  fi
  exit 1
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-fastmail: run as %s without sudo so encrypted .age files and repo state stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ ! -f "$rules_file" || ! -f "$enrollment_file" ]]; then
  printf 'host-setup-fastmail: expected %s and %s inside NH_FLAKE (%s).\n' \
    "$rules_file" "$enrollment_file" "$flake_dir" >&2
  exit 1
fi

if ! command -v nix-instantiate >/dev/null 2>&1; then
  printf 'host-setup-fastmail: nix-instantiate is required on PATH.\n' >&2
  exit 1
fi

read_recipients() {
  local secret_name="$1"
  local -n out_keys="$2"
  local keys_json=""
  keys_json="$(nix-instantiate --json --eval --strict \
    --argstr rules "$rules_file" \
    --argstr secret "$secret_name" \
    -E '{ rules, secret }: (builtins.getAttr secret (import (/. + rules))).publicKeys')"
  mapfile -t out_keys < <(jq -r '.[]' <<<"$keys_json")

  local -a age_keys=()
  local key=""
  for key in "${out_keys[@]}"; do
    if [[ "$key" == age1* ]]; then
      age_keys+=("$key")
    fi
  done
  if [[ ${#age_keys[@]} -lt 2 ]]; then
    printf 'host-setup-fastmail: %s requires at least two age1 recipients (host key + recovery key).\n' "$secret_name" >&2
    return 1
  fi
}

sync_jj_state() {
  if [[ -d "$flake_dir/.jj" ]] && command -v jj >/dev/null 2>&1; then
    (cd "$flake_dir" && jj --no-pager status >/dev/null)
  fi
}

token_value=""
read_token() {
  local label="$1"
  local token=""
  if [[ -t 0 ]]; then
    read -r -s -p "Enter Fastmail $label API token: " token
    printf '\n' >&2
  else
    IFS= read -r token || true
  fi
  token="${token%$'\r'}"
  token="${token#"${token%%[![:space:]]*}"}"
  token="${token%"${token##*[![:space:]]}"}"
  if [[ -z "$token" ]]; then
    printf 'host-setup-fastmail: empty token for %s\n' "$label" >&2
    return 1
  fi
  if [[ "$token" != fmu1-* ]]; then
    printf "host-setup-fastmail: warning: token for %s does not start with 'fmu1-'\n" "$label" >&2
  fi
  token_value="$token"
}

tmp_dir="$(mktemp -d)"
chmod 0700 "$tmp_dir"

if [[ "$mode" == "rekey" ]]; then
  if [[ -n "$identity_path" ]]; then
    if [[ ! -r "$identity_path" ]]; then
      printf 'host-setup-fastmail: cannot read identity key: %s\n' "$identity_path" >&2
      exit 1
    fi
  else
    if ! run_as_root test -s /etc/age/host.key; then
      printf "host-setup-fastmail: missing /etc/age/host.key; pass -i <recovery.key> or run 'host-setup age-key'.\n" >&2
      exit 1
    fi
  fi

  local_file=""
  for local_file in fastmail-jmap-notify.age fastmail-jmap-mail.age; do
    target_path="$rules_dir/$local_file"
    if [[ ! -s "$target_path" ]]; then
      printf 'host-setup-fastmail: missing %s to rekey.\n' "$target_path" >&2
      exit 1
    fi
    recipients=()
    read_recipients "$local_file" recipients
    encrypt_args=()
    for recipient in "${recipients[@]}"; do
      encrypt_args+=(-r "$recipient")
    done
    tmp_out="$tmp_dir/$local_file"
    if [[ -n "$identity_path" ]]; then
      age -d -i "$identity_path" "$target_path" | age "${encrypt_args[@]}" -o "$tmp_out"
    else
      run_as_root age -d -i /etc/age/host.key "$target_path" | age "${encrypt_args[@]}" -o "$tmp_out"
    fi
    chmod 0644 "$tmp_out"
    mv -f "$tmp_out" "$target_path"
    printf 'Rekeyed %s\n' "$target_path"
  done

  sync_jj_state
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
  exit 0
fi

if ! host_enrolled_in_repo; then
  printf "host-setup-fastmail: host '%s' is not in %s.\n" "$HOST_NAME" "$enrollment_file" >&2
  printf "Run 'host-setup age-key', add '%s = \"age1...\";' to %s, then re-run 'host-setup fastmail' or '--rekey'.\n" \
    "$HOST_NAME" "$enrollment_file" >&2
  exit 1
fi

if ! run_as_root test -s /etc/age/host.key; then
  printf "host-setup-fastmail: missing /etc/age/host.key.\n" >&2
  printf "Run 'host-setup age-key' first, ensure %s matches its public key, then retry.\n" "$enrollment_file" >&2
  exit 1
fi

if [[ "$force" == "false" && "$scope" == "both" ]]; then
  if [[ -r "$NOTIFY_SECRET_PATH" && -s "$NOTIFY_SECRET_PATH" && -r "$MAIL_SECRET_PATH" && -s "$MAIL_SECRET_PATH" ]]; then
    printf 'Fastmail JMAP tokens are already provisioned on %s (use --force to rotate).\n' "$HOST_NAME"
    exit 0
  fi
  if [[ -s "$notify_age" && -s "$mail_age" ]]; then
    printf 'Encrypted Fastmail JMAP secrets already exist for enrolled host %s:\n  %s\n  %s\n' \
      "$HOST_NAME" "$notify_age" "$mail_age"
    printf "Run 'nh os switch' to decrypt them (or re-run with --force to overwrite tokens).\n"
    exit 0
  fi
fi

targets=()
labels=()
if [[ "$scope" == "both" || "$scope" == "notify" ]]; then
  if [[ "$force" == "true" || "$scope" == "notify" || ! -s "$notify_age" ]]; then
    targets+=("fastmail-jmap-notify.age")
    labels+=("JMAP notify (Mail read-only)")
  fi
fi
if [[ "$scope" == "both" || "$scope" == "mail" ]]; then
  if [[ "$force" == "true" || "$scope" == "mail" || ! -s "$mail_age" ]]; then
    targets+=("fastmail-jmap-mail.age")
    labels+=("JMAP mail (Mail + Submission)")
  fi
fi

for idx in "${!targets[@]}"; do
  secret_name="${targets[$idx]}"
  label="${labels[$idx]}"
  target_path="$rules_dir/$secret_name"
  recipients=()
  read_recipients "$secret_name" recipients
  encrypt_args=()
  for recipient in "${recipients[@]}"; do
    encrypt_args+=(-r "$recipient")
  done

  token_value=""
  read_token "$label"
  tmp_in="$tmp_dir/token.txt"
  tmp_out="$tmp_dir/$secret_name"
  umask 077
  printf '%s' "$token_value" > "$tmp_in"
  age "${encrypt_args[@]}" -o "$tmp_out" < "$tmp_in"
  rm -f -- "$tmp_in"
  chmod 0644 "$tmp_out"
  mv -f "$tmp_out" "$target_path"
  printf 'Encrypted %s\n' "$target_path"
done

sync_jj_state
printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
printf '  Disable in-app desktop notifications in Fastmail Desktop so Noctalia stays the single owner.\n'
