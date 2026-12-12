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
  -i, --identity KEY  Identity key path for --rekey (defaults to $AGE_IDENTITY_PATH via sudo)
  -h, --help          Show this help and post-setup steps

Token scopes (Fastmail -> Settings -> Privacy & Security -> Integrations -> API tokens):
  1. fastmail-jmap-notify.age  Mail (read-only) -> decrypted to $NOTIFY_SECRET_PATH
  2. fastmail-jmap-mail.age    Mail + Submission -> decrypted to $MAIL_SECRET_PATH

After encrypting or rekeying:
  nh os switch
  # Also disable in-app desktop notifications in Fastmail Desktop so Noctalia stays the single owner.
EOF
}

staged_files=()
staged_targets=()
cleanup_staged() {
  if [[ ${#staged_files[@]} -gt 0 ]]; then
    rm -f -- "${staged_files[@]}"
  fi
}
trap cleanup_staged EXIT

stage_file() {
  local tmp_path="$1"
  local target_path="$2"
  staged_files+=("$tmp_path")
  staged_targets+=("$target_path")
}

# Prints JSON array of enrolled host names to stdout; returns 2 on evaluation/schema failure.
# Callers verify enrollment_file and nix-instantiate exist before invoking.
eval_enrolled_hosts_json() {
  local hosts_json=""
  if ! hosts_json="$(nix-instantiate --json --eval --strict --argstr file "$enrollment_file" -E '{ file }: builtins.attrNames (import (/. + file)).hosts')"; then
    printf 'host-setup-fastmail: failed to evaluate %s\n' "$enrollment_file" >&2
    return 2
  fi
  if ! jq -e 'type == "array"' >/dev/null <<<"$hosts_json"; then
    printf 'host-setup-fastmail: unexpected host list from %s\n' "$enrollment_file" >&2
    return 2
  fi
  printf '%s' "$hosts_json"
}

load_recipients() {
  local secret_name="$1"
  local enrolled_count="$2"
  local keys_json=""
  keys_json="$(nix-instantiate --json --eval --strict \
    --argstr rules "$rules_file" \
    --argstr secret "$secret_name" \
    -E '{ rules, secret }: (builtins.getAttr secret (import (/. + rules))).publicKeys')"

  local unique_age_count=""
  unique_age_count="$(jq -r '[.[] | select(startswith("age1"))] | unique | length' <<<"$keys_json")"
  if [[ "$unique_age_count" -le "$enrolled_count" ]]; then
    printf 'host-setup-fastmail: %s requires an independent administrator age1 recovery recipient in addition to all %s enrolled hosts.\n' \
      "$secret_name" "$enrolled_count" >&2
    return 1
  fi

  jq -r '.[]' <<<"$keys_json"
}

recipients_to_age_args() {
  local raw="$1"
  local -n out_args="$2"
  local -a recipients=()
  mapfile -t recipients <<<"$raw"
  out_args=()
  local recipient=""
  for recipient in "${recipients[@]}"; do
    [[ -n "$recipient" ]] && out_args+=(-r "$recipient")
  done
}

read_token() {
  local label="$1"
  local token=""
  if [[ -t 0 ]]; then
    read -r -s -p "Enter Fastmail $label API token: " token || true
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
  printf '%s' "$token"
}

sync_jj_state() {
  if [[ -d "$flake_dir/.jj" ]] && command -v jj >/dev/null 2>&1; then
    (cd "$flake_dir" && jj --no-pager status >/dev/null)
  fi
}

commit_staged_files() {
  local verb="$1"
  local idx=0
  for idx in "${!staged_targets[@]}"; do
    mv -f "${staged_files[$idx]}" "${staged_targets[$idx]}"
    printf '%s %s\n' "$verb" "${staged_targets[$idx]}"
  done
  staged_files=()
  staged_targets=()
  sync_jj_state
}

run_status() {
  local live_enrolled="$HOST_ENROLLED"
  if [[ -f "$enrollment_file" ]] && command -v nix-instantiate >/dev/null 2>&1; then
    local hosts_json=""
    if hosts_json="$(eval_enrolled_hosts_json)"; then
      if jq -e --arg host "$HOST_NAME" 'index($host) != null' >/dev/null <<<"$hosts_json"; then
        live_enrolled="true"
      else
        live_enrolled="false"
      fi
    else
      live_enrolled="unknown"
    fi
  fi

  local notify_age_state=""
  local mail_age_state=""
  if [[ ! -d "$rules_dir" ]]; then
    notify_age_state="unknown (repo dir absent: $rules_dir)"
    mail_age_state="unknown (repo dir absent: $rules_dir)"
  else
    notify_age_state="missing"
    [[ -s "$notify_age" ]] && notify_age_state="present ($notify_age)"
    mail_age_state="missing"
    [[ -s "$mail_age" ]] && mail_age_state="present ($mail_age)"
  fi

  local notify_runtime="missing ($NOTIFY_SECRET_PATH)"
  local notify_ok=false
  if [[ -r "$NOTIFY_SECRET_PATH" && -s "$NOTIFY_SECRET_PATH" ]]; then
    notify_runtime="present ($NOTIFY_SECRET_PATH)"
    notify_ok=true
  fi

  local mail_runtime="missing ($MAIL_SECRET_PATH)"
  local mail_ok=false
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
    return 0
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
  return 1
}

run_rekey() {
  local enrolled_count="$1"
  if [[ -n "$identity_path" ]]; then
    if [[ ! -r "$identity_path" ]]; then
      printf 'host-setup-fastmail: cannot read identity key: %s\n' "$identity_path" >&2
      return 1
    fi
  elif ! sudo test -s "$AGE_IDENTITY_PATH"; then
    printf "host-setup-fastmail: missing %s; pass -i <recovery.key> or run 'host-setup age-key'.\n" "$AGE_IDENTITY_PATH" >&2
    return 1
  fi

  local -a rekey_files=(fastmail-jmap-notify.age fastmail-jmap-mail.age)
  local -a rekey_recipients=()
  local idx=0
  for idx in "${!rekey_files[@]}"; do
    local local_file="${rekey_files[$idx]}"
    local target_path="$rules_dir/$local_file"
    if [[ ! -s "$target_path" ]]; then
      printf 'host-setup-fastmail: missing %s to rekey.\n' "$target_path" >&2
      return 1
    fi
    rekey_recipients[idx]="$(load_recipients "$local_file" "$enrolled_count")"
  done

  local age_bin=""
  age_bin="$(command -v age)"
  for idx in "${!rekey_files[@]}"; do
    local local_file="${rekey_files[$idx]}"
    local target_path="$rules_dir/$local_file"
    local -a encrypt_args=()
    recipients_to_age_args "${rekey_recipients[$idx]}" encrypt_args
    local tmp_out=""
    tmp_out="$(mktemp "$rules_dir/.$local_file.XXXXXX")"
    stage_file "$tmp_out" "$target_path"
    if [[ -n "$identity_path" ]]; then
      "$age_bin" -d -i "$identity_path" "$target_path" | "$age_bin" "${encrypt_args[@]}" -o "$tmp_out"
    else
      sudo "$age_bin" -d -i "$AGE_IDENTITY_PATH" "$target_path" | "$age_bin" "${encrypt_args[@]}" -o "$tmp_out"
    fi
    chmod 0644 "$tmp_out"
  done

  commit_staged_files "Rekeyed"
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
}

run_setup() {
  local hosts_json="$1"
  local enrolled_count="$2"

  if ! jq -e --arg host "$HOST_NAME" 'index($host) != null' >/dev/null <<<"$hosts_json"; then
    printf "host-setup-fastmail: host '%s' is not in %s.\n" "$HOST_NAME" "$enrollment_file" >&2
    printf "Run 'host-setup age-key', add '%s = \"age1...\";' to %s, then re-run 'host-setup fastmail' or '--rekey'.\n" \
      "$HOST_NAME" "$enrollment_file" >&2
    return 1
  fi

  if ! sudo test -s "$AGE_IDENTITY_PATH"; then
    printf "host-setup-fastmail: missing %s.\n" "$AGE_IDENTITY_PATH" >&2
    printf "Run 'host-setup age-key' first, ensure %s matches its public key, then retry.\n" "$enrollment_file" >&2
    return 1
  fi

  if [[ "$force" == "false" && "$scope" == "both" ]]; then
    if [[ -r "$NOTIFY_SECRET_PATH" && -s "$NOTIFY_SECRET_PATH" && -r "$MAIL_SECRET_PATH" && -s "$MAIL_SECRET_PATH" ]]; then
      printf 'Fastmail JMAP tokens are already provisioned on %s (use --force to rotate).\n' "$HOST_NAME"
      return 0
    fi
    if [[ -s "$notify_age" && -s "$mail_age" ]]; then
      local age_bin=""
      age_bin="$(command -v age)"
      if sudo "$age_bin" -d -i "$AGE_IDENTITY_PATH" "$notify_age" >/dev/null 2>&1 \
        && sudo "$age_bin" -d -i "$AGE_IDENTITY_PATH" "$mail_age" >/dev/null 2>&1; then
        printf 'Encrypted Fastmail JMAP secrets are decryptable by %s:\n  %s\n  %s\n' \
          "$HOST_NAME" "$notify_age" "$mail_age"
        printf "Run 'nh os switch' to decrypt them (or re-run with --force to overwrite tokens).\n"
        return 0
      fi
      printf 'host-setup-fastmail: existing .age files cannot be decrypted by %s (%s).\n' \
        "$HOST_NAME" "$AGE_IDENTITY_PATH" >&2
      printf "Run 'host-setup fastmail --rekey -i <recovery.key>' (or rekey from an already-enrolled workstation), or pass --force to overwrite tokens.\n" >&2
      return 1
    fi
  fi

  local -a targets=()
  local -a labels=()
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

  # Validate recipient lists for every target before prompting for any secret token.
  local -a target_recipients=()
  local idx=0
  for idx in "${!targets[@]}"; do
    target_recipients[idx]="$(load_recipients "${targets[$idx]}" "$enrolled_count")"
  done

  for idx in "${!targets[@]}"; do
    local secret_name="${targets[$idx]}"
    local label="${labels[$idx]}"
    local target_path="$rules_dir/$secret_name"
    local -a encrypt_args=()
    recipients_to_age_args "${target_recipients[$idx]}" encrypt_args

    local token=""
    token="$(read_token "$label")"
    local tmp_out=""
    tmp_out="$(mktemp "$rules_dir/.$secret_name.XXXXXX")"
    stage_file "$tmp_out" "$target_path"
    printf '%s' "$token" | age "${encrypt_args[@]}" -o "$tmp_out"
    chmod 0644 "$tmp_out"
  done

  commit_staged_files "Encrypted"
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
  printf '  Disable in-app desktop notifications in Fastmail Desktop so Noctalia stays the single owner.\n'
}

main() {
  mode="setup"
  force=false
  scope="both"
  identity_path=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        usage
        return 0
        ;;
      --status)
        if [[ "$mode" == "rekey" ]]; then
          printf 'host-setup-fastmail: --status and --rekey cannot be combined\n' >&2
          return 2
        fi
        mode="status"
        shift
        ;;
      --rekey)
        if [[ "$mode" == "status" ]]; then
          printf 'host-setup-fastmail: --status and --rekey cannot be combined\n' >&2
          return 2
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
          return 2
        fi
        scope="notify"
        shift
        ;;
      --mail-only)
        if [[ "$scope" == "notify" ]]; then
          printf 'host-setup-fastmail: --notify-only and --mail-only cannot be combined\n' >&2
          return 2
        fi
        scope="mail"
        shift
        ;;
      -i|--identity)
        if [[ $# -lt 2 || -z "$2" ]]; then
          printf 'host-setup-fastmail: missing or empty value for %s\n' "$1" >&2
          return 2
        fi
        identity_path="$2"
        shift 2
        ;;
      *)
        printf 'host-setup-fastmail: unknown argument: %s\n' "$1" >&2
        usage >&2
        return 2
        ;;
    esac
  done

  if [[ -n "$identity_path" && "$mode" != "rekey" ]]; then
    printf 'host-setup-fastmail: -i/--identity is only valid with --rekey\n' >&2
    return 2
  fi
  if [[ "$mode" == "rekey" && "$force" == "true" ]]; then
    printf 'host-setup-fastmail: --rekey cannot be combined with --force\n' >&2
    return 2
  fi
  if [[ "$mode" == "rekey" && "$scope" != "both" ]]; then
    printf 'host-setup-fastmail: --rekey cannot be combined with --notify-only or --mail-only\n' >&2
    return 2
  fi
  if [[ "$mode" == "status" && ( "$force" == "true" || "$scope" != "both" ) ]]; then
    printf 'host-setup-fastmail: --status cannot be combined with --force, --notify-only, or --mail-only\n' >&2
    return 2
  fi

  local flake_dir_raw="${NH_FLAKE:-$DEFAULT_FLAKE_DIR}"
  flake_dir="$flake_dir_raw"
  if [[ -d "$flake_dir_raw" ]]; then
    flake_dir="$(cd "$flake_dir_raw" && pwd -P)"
  fi
  rules_dir="$flake_dir/roles/jungblee-workstation"
  rules_file="$rules_dir/fastmail-agenix-rules.nix"
  enrollment_file="$rules_dir/fastmail-enrollment.nix"
  notify_age="$rules_dir/fastmail-jmap-notify.age"
  mail_age="$rules_dir/fastmail-jmap-mail.age"

  if [[ "$mode" == "status" ]]; then
    run_status
    return $?
  fi

  if [[ "$(id -u)" -eq 0 ]]; then
    printf 'host-setup-fastmail: run as %s without sudo so encrypted .age files and repo state stay user-owned.\n' "$USER_NAME" >&2
    return 1
  fi
  if [[ ! -f "$rules_file" || ! -f "$enrollment_file" ]]; then
    printf 'host-setup-fastmail: expected %s and %s inside NH_FLAKE (%s).\n' \
      "$rules_file" "$enrollment_file" "$flake_dir" >&2
    return 1
  fi
  if ! command -v nix-instantiate >/dev/null 2>&1; then
    printf 'host-setup-fastmail: nix-instantiate is required on PATH.\n' >&2
    return 1
  fi

  local hosts_json=""
  hosts_json="$(eval_enrolled_hosts_json)" || return 1
  local enrolled_host_count=""
  enrolled_host_count="$(jq -r 'length' <<<"$hosts_json")"

  case "$mode" in
    rekey) run_rekey "$enrolled_host_count" ;;
    setup) run_setup "$hosts_json" "$enrolled_host_count" ;;
  esac
}

main "$@"
