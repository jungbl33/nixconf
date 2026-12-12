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

# Prints JSON object of enrolled host -> age1 public key to stdout; returns 2 on
# evaluation or schema failure. Callers verify enrollment_file and nix-instantiate exist.
eval_enrollment_hosts_json() {
  local enrollment_file="$1"
  local hosts_json=""
  if ! hosts_json="$(nix-instantiate --json --eval --strict --argstr file "$enrollment_file" -E '{ file }: (import (/. + file)).hosts')"; then
    printf 'host-setup-fastmail: failed to evaluate %s\n' "$enrollment_file" >&2
    return 2
  fi
  if ! jq -e 'type == "object" and ([.[] | type == "string" and startswith("age1")] | all)' >/dev/null <<<"$hosts_json"; then
    printf 'host-setup-fastmail: unexpected or non-age1 host key map in %s\n' "$enrollment_file" >&2
    return 2
  fi
  printf '%s' "$hosts_json"
}

load_recipients() {
  local rules_file="$1"
  local secret_name="$2"
  local hosts_json="$3"
  local keys_json=""
  if ! keys_json="$(nix-instantiate --json --eval --strict \
    --argstr rules "$rules_file" \
    --argstr secret "$secret_name" \
    -E '{ rules, secret }: (builtins.getAttr secret (import (/. + rules))).publicKeys')"; then
    printf 'host-setup-fastmail: failed to evaluate recipients for %s in %s\n' "$secret_name" "$rules_file" >&2
    return 1
  fi

  if ! jq -e --argjson hosts "$hosts_json" '
    type == "array"
    and length > 0
    and ([.[] | type == "string" and startswith("age1")] | all)
    and ([$hosts[] as $hk | index($hk) != null] | all)
    and (any(.[]; . as $r | ([$hosts[]] | index($r)) == null))
  ' >/dev/null <<<"$keys_json"; then
    printf 'host-setup-fastmail: %s requires every enrolled host key plus an independent administrator age1 recovery recipient.\n' \
      "$secret_name" >&2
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
    if [[ -z "$recipient" ]]; then
      continue
    fi
    if [[ "$recipient" != age1* ]]; then
      printf 'host-setup-fastmail: invalid age recipient: %s\n' "$recipient" >&2
      return 1
    fi
    out_args+=(-r "$recipient")
  done
  if [[ ${#out_args[@]} -eq 0 ]]; then
    printf 'host-setup-fastmail: no age recipients found\n' >&2
    return 1
  fi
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

check_identity_key_as_root() {
  local key_path="$1"
  local probe_state=""
  # Inspect the root-only identity key in one sudo call so sudo cancellation
  # is never misreported as a missing key.
  # shellcheck disable=SC2016
  if ! probe_state="$(sudo "$BASH" -euo pipefail -c '
    if [[ -L "$1" ]]; then
      printf "symlink\n"
    elif [[ ! -e "$1" ]]; then
      printf "missing\n"
    elif [[ ! -f "$1" ]]; then
      printf "non-regular\n"
    elif [[ -s "$1" ]]; then
      printf "present\n"
    else
      printf "empty\n"
    fi
  ' _ "$key_path")"; then
    printf 'host-setup-fastmail: failed to inspect %s as root (sudo cancelled or unavailable).\n' "$key_path" >&2
    return 2
  fi
  if [[ "$probe_state" != "present" ]]; then
    printf 'host-setup-fastmail: %s is %s.\n' "$key_path" "$probe_state" >&2
    return 1
  fi
  return 0
}

sync_jj_state() {
  local flake_dir="$1"
  if [[ -d "$flake_dir/.jj" ]] && command -v jj >/dev/null 2>&1; then
    (cd "$flake_dir" && jj --no-pager status >/dev/null)
  fi
}

commit_staged_files() {
  local flake_dir="$1"
  local verb="$2"
  local idx=0
  for idx in "${!staged_targets[@]}"; do
    mv -f "${staged_files[$idx]}" "${staged_targets[$idx]}"
    printf '%s %s\n' "$verb" "${staged_targets[$idx]}"
  done
  staged_files=()
  staged_targets=()
  sync_jj_state "$flake_dir"
}

run_status() {
  local rules_dir="$1"
  local enrollment_file="$2"
  local notify_age="$3"
  local mail_age="$4"

  local live_enrolled="unknown"
  if [[ -f "$enrollment_file" ]] && command -v nix-instantiate >/dev/null 2>&1; then
    local hosts_json=""
    if hosts_json="$(eval_enrollment_hosts_json "$enrollment_file")"; then
      if jq -e --arg host "$HOST_NAME" 'has($host)' >/dev/null <<<"$hosts_json"; then
        live_enrolled="true"
      else
        live_enrolled="false"
      fi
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

  if [[ ! -d "$rules_dir" ]]; then
    printf "\nNext: set NH_FLAKE to your nixconf checkout (missing %s) and re-run 'host-setup fastmail --status'.\n" \
      "$rules_dir"
  elif [[ "$live_enrolled" == "unknown" ]]; then
    printf "\nNext: verify %s evaluates cleanly with nix-instantiate, then re-run 'host-setup fastmail --status'.\n" \
      "$enrollment_file"
  elif [[ "$live_enrolled" == "false" ]]; then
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
  local flake_dir="$1"
  local rules_dir="$2"
  local rules_file="$3"
  local hosts_json="$4"
  local identity_path="$5"

  if [[ -n "$identity_path" ]]; then
    if [[ ! -r "$identity_path" ]]; then
      printf 'host-setup-fastmail: cannot read identity key: %s\n' "$identity_path" >&2
      return 1
    fi
  else
    local key_rc=0
    check_identity_key_as_root "$AGE_IDENTITY_PATH" || key_rc=$?
    if [[ "$key_rc" -eq 1 ]]; then
      printf "Pass -i <recovery.key> or run 'host-setup age-key'.\n" >&2
      return 1
    elif [[ "$key_rc" -ne 0 ]]; then
      return 1
    fi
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
    rekey_recipients[idx]="$(load_recipients "$rules_file" "$local_file" "$hosts_json")"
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

  commit_staged_files "$flake_dir" "Rekeyed"
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
}

run_setup() {
  local flake_dir="$1"
  local rules_dir="$2"
  local rules_file="$3"
  local enrollment_file="$4"
  local notify_age="$5"
  local mail_age="$6"
  local hosts_json="$7"
  local force="$8"
  local scope="$9"

  if ! jq -e --arg host "$HOST_NAME" 'has($host)' >/dev/null <<<"$hosts_json"; then
    printf "host-setup-fastmail: host '%s' is not in %s.\n" "$HOST_NAME" "$enrollment_file" >&2
    printf "Run 'host-setup age-key', add '%s = \"age1...\";' to %s, then re-run 'host-setup fastmail' or '--rekey'.\n" \
      "$HOST_NAME" "$enrollment_file" >&2
    return 1
  fi

  local key_rc=0
  check_identity_key_as_root "$AGE_IDENTITY_PATH" || key_rc=$?
  if [[ "$key_rc" -eq 1 ]]; then
    printf "Run 'host-setup age-key' first, ensure %s matches its public key, then retry.\n" "$enrollment_file" >&2
    return 1
  elif [[ "$key_rc" -ne 0 ]]; then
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
      local decrypt_err=""
      # shellcheck disable=SC2016
      if decrypt_err="$(sudo "$BASH" -euo pipefail -c '
        age_bin="$1"
        key_path="$2"
        notify_age="$3"
        mail_age="$4"
        "$age_bin" -d -i "$key_path" "$notify_age" >/dev/null
        "$age_bin" -d -i "$key_path" "$mail_age" >/dev/null
      ' _ "$age_bin" "$AGE_IDENTITY_PATH" "$notify_age" "$mail_age" 2>&1)"; then
        printf 'Encrypted Fastmail JMAP secrets are decryptable by %s:\n  %s\n  %s\n' \
          "$HOST_NAME" "$notify_age" "$mail_age"
        printf "Run 'nh os switch' to decrypt them (or re-run with --force to overwrite tokens).\n"
        return 0
      fi
      printf 'host-setup-fastmail: failed to decrypt existing .age files on %s (%s): %s\n' \
        "$HOST_NAME" "$AGE_IDENTITY_PATH" "${decrypt_err:-unknown error}" >&2
      printf "If sudo was cancelled, retry. Otherwise run 'host-setup fastmail --rekey -i <recovery.key>' or pass --force to overwrite tokens.\n" >&2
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
    target_recipients[idx]="$(load_recipients "$rules_file" "${targets[$idx]}" "$hosts_json")"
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

  commit_staged_files "$flake_dir" "Encrypted"
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
  printf '  Disable in-app desktop notifications in Fastmail Desktop so Noctalia stays the single owner.\n'
}

main() {
  local mode="setup"
  local force=false
  local scope="both"
  local identity_path=""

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
  local flake_dir="$flake_dir_raw"
  if [[ -d "$flake_dir_raw" ]]; then
    flake_dir="$(cd "$flake_dir_raw" && pwd -P)"
  fi
  local rules_dir="$flake_dir/roles/jungblee-workstation"
  local rules_file="$rules_dir/fastmail-agenix-rules.nix"
  local enrollment_file="$rules_dir/fastmail-enrollment.nix"
  local notify_age="$rules_dir/fastmail-jmap-notify.age"
  local mail_age="$rules_dir/fastmail-jmap-mail.age"

  if [[ "$mode" == "status" ]]; then
    run_status "$rules_dir" "$enrollment_file" "$notify_age" "$mail_age"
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
  hosts_json="$(eval_enrollment_hosts_json "$enrollment_file")" || return 1

  case "$mode" in
    rekey) run_rekey "$flake_dir" "$rules_dir" "$rules_file" "$hosts_json" "$identity_path" ;;
    setup) run_setup "$flake_dir" "$rules_dir" "$rules_file" "$enrollment_file" "$notify_age" "$mail_age" "$hosts_json" "$force" "$scope" ;;
  esac
}

main "$@"
