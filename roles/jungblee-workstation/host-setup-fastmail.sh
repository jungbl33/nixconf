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
EOF
}

policy_file="${FASTMAIL_POLICY_NIX:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fastmail-policy.nix}"

staged_files=()
staged_targets=()
tx_backups=()
tx_in_progress=false

rollback_transaction() {
  if [[ "$tx_in_progress" != "true" ]]; then
    return 0
  fi
  local idx target backup staged rollback_ok=true
  for (( idx = ${#staged_targets[@]} - 1; idx >= 0; idx-- )); do
    target="${staged_targets[$idx]}"
    staged="${staged_files[$idx]:-}"
    backup="${tx_backups[$idx]:-}"
    # Check filesystem state directly: if the staged file was moved away,
    # target now holds our replacement even if a signal arrived mid-commit.
    if [[ -z "$staged" || ! -e "$staged" ]]; then
      if [[ -z "$backup" ]]; then
        rm -f -- "$target"
      elif ! mv -fT -- "$backup" "$target"; then
        printf 'host-setup-fastmail: rollback failed, restore %s from %s\n' "$target" "$backup" >&2
        rollback_ok=false
        continue
      fi
      tx_backups[idx]=""
    fi
  done
  if [[ "$rollback_ok" == "true" ]]; then
    for backup in "${tx_backups[@]}"; do
      [[ -n "$backup" ]] && rm -f -- "$backup"
    done
    tx_backups=()
  fi
  tx_in_progress=false
}

# shellcheck disable=SC2329
cleanup_on_exit() {
  local exit_rc=$?
  trap - EXIT INT TERM
  rollback_transaction
  local tmp=""
  for tmp in "${staged_files[@]}"; do
    [[ -n "$tmp" ]] && rm -f -- "$tmp"
  done
  staged_files=()
  exit "$exit_rc"
}
trap cleanup_on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

stage_file() {
  local tmp_path="$1"
  local target_path="$2"
  staged_files+=("$tmp_path")
  staged_targets+=("$target_path")
}

eval_enrollment_json() {
  local enrollment_file="$1"
  local result_json=""
  if ! result_json="$(nix-instantiate --json --eval --strict \
    --argstr policy "$policy_file" \
    --argstr file "$enrollment_file" \
    -E '{ policy, file }:
      let
        p = import (/. + policy);
        e = import (/. + file);
      in { valid = p.validEnrollment e; enrollment = e; }')"; then
    printf 'host-setup-fastmail: failed to evaluate %s\n' "$enrollment_file" >&2
    return 2
  fi
  if ! jq -e '.valid == true' >/dev/null <<<"$result_json"; then
    printf 'host-setup-fastmail: invalid host keys or independent age1 recovery keys in %s\n' "$enrollment_file" >&2
    return 2
  fi
  jq -c '.enrollment' <<<"$result_json"
}

load_recipients() {
  local rules_file="$1"
  local secret_name="$2"
  local enrollment_file="$3"
  local result_json=""
  if ! result_json="$(nix-instantiate --json --eval --strict \
    --argstr policy "$policy_file" \
    --argstr enrollment "$enrollment_file" \
    --argstr rules "$rules_file" \
    --argstr secret "$secret_name" \
    -E '{ policy, enrollment, rules, secret }:
      let
        p = import (/. + policy);
        e = import (/. + enrollment);
        keys = (builtins.getAttr secret (import (/. + rules))).publicKeys;
      in { valid = p.validRecipients e keys; inherit keys; }')"; then
    printf 'host-setup-fastmail: failed to evaluate recipients for %s in %s\n' "$secret_name" "$rules_file" >&2
    return 1
  fi

  if ! jq -e '.valid == true' >/dev/null <<<"$result_json"; then
    printf 'host-setup-fastmail: %s requires the enrolled host and independent administrator age1 recovery recipients.\n' \
      "$secret_name" >&2
    return 1
  fi

  local -a recipients=()
  local lines
  lines="$(jq -er '.keys[]' <<<"$result_json")" || return 1
  mapfile -t recipients <<<"$lines"
  local recipient
  for recipient in "${recipients[@]}"; do
    if ! age -r "$recipient" </dev/null >/dev/null; then
      printf 'host-setup-fastmail: invalid age recipient for %s\n' "$secret_name" >&2
      return 1
    fi
  done
  printf '%s\n' "${recipients[@]}"
}

recipients_to_age_args() {
  local -n out_args="$2"
  local recipient
  out_args=()
  while IFS= read -r recipient; do
    out_args+=(-r "$recipient")
  done <<<"$1"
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
  local flake_dir="$1"
  if [[ -d "$flake_dir/.jj" ]] && command -v jj >/dev/null 2>&1; then
    (cd "$flake_dir" && jj --no-pager status >/dev/null)
  fi
}

commit_staged_files() {
  local flake_dir="$1"
  local verb="$2"
  local overwrite="$3"
  local idx target backup
  local -a move_args=(-T)
  if [[ "$overwrite" != true ]]; then
    move_args+=(--update=none-fail)
  fi
  tx_backups=()
  tx_in_progress=true
  for target in "${staged_targets[@]}"; do
    backup=""
    if [[ -e "$target" ]]; then
      backup="$(mktemp "$target.backup.XXXXXX")"
      tx_backups+=("$backup")
      cp -pT -- "$target" "$backup"
    else
      tx_backups+=("")
    fi
  done
  for idx in "${!staged_targets[@]}"; do
    if ! mv "${move_args[@]}" -- "${staged_files[$idx]}" "${staged_targets[$idx]}"; then
      rollback_transaction
      return 1
    fi
    staged_files[idx]=""
  done
  tx_in_progress=false
  for backup in "${tx_backups[@]}"; do
    [[ -n "$backup" ]] && rm -f -- "$backup"
  done
  tx_backups=()
  staged_files=()
  for target in "${staged_targets[@]}"; do
    printf '%s %s\n' "$verb" "$target"
  done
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
    local enrollment_json=""
    if enrollment_json="$(eval_enrollment_json "$enrollment_file")"; then
      if jq -e --arg host "$HOST_NAME" '.hosts | has($host)' >/dev/null <<<"$enrollment_json"; then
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

  if [[ "$HOST_ENROLLED" == "true" && "$live_enrolled" == "true" && -d "$rules_dir" && -s "$notify_age" && -s "$mail_age" && "$notify_ok" == "true" && "$mail_ok" == "true" ]]; then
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
  elif [[ "$HOST_ENROLLED" != "true" ]]; then
    printf "\nNext: run 'nh os switch' so this build enrolls %s with the repo Fastmail secrets.\n" \
      "$HOST_NAME"
  else
    printf "\nNext: run 'nh os switch' to decrypt both tokens to %s and %s.\n" \
      "$NOTIFY_SECRET_PATH" "$MAIL_SECRET_PATH"
  fi
  return 1
}

verify_host_identity() {
  local enrollment_file="$1" enrollment_json="$2"
  if ! jq -e --arg host "$HOST_NAME" '.hosts | has($host)' >/dev/null <<<"$enrollment_json"; then
    printf "host-setup-fastmail: host '%s' is not in %s.\n" "$HOST_NAME" "$enrollment_file" >&2
    printf "Run 'host-setup age-key', add '%s = \"age1...\";' to %s, then re-run 'host-setup fastmail' or '--rekey'.\n" \
      "$HOST_NAME" "$enrollment_file" >&2
    return 1
  fi

  local age_keygen_bin="" probe_out=""
  age_keygen_bin="$(command -v age-keygen)"
  # Inspect the root-only identity key and derive its public key in one sudo
  # call so sudo cancellation is never misreported as a missing or corrupt key.
  # shellcheck disable=SC2016
  if ! probe_out="$(sudo "$BASH" -euo pipefail -c '
    age_keygen="$1"
    key_path="$2"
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
    printf "%s\n%s\n%s\nend\n" "$key_state" "$pub_key" "$key_detail"
  ' _ "$age_keygen_bin" "$AGE_IDENTITY_PATH")"; then
    printf 'host-setup-fastmail: failed to inspect %s as root (sudo cancelled or unavailable).\n' "$AGE_IDENTITY_PATH" >&2
    return 1
  fi

  local key_state="" public_key="" key_detail="" sentinel=""
  if ! {
    IFS= read -r key_state
    IFS= read -r public_key
    IFS= read -r key_detail
    IFS= read -r sentinel
  } <<<"$probe_out" || [[ "$sentinel" != "end" ]]; then
    printf 'host-setup-fastmail: incomplete root probe output for %s.\n' "$AGE_IDENTITY_PATH" >&2
    return 1
  fi

  case "$key_state" in
    present) ;;
    corrupt)
      printf 'host-setup-fastmail: %s is corrupt (%s)\n' "$AGE_IDENTITY_PATH" "$key_detail" >&2
      return 1
      ;;
    *)
      printf 'host-setup-fastmail: %s is %s.\n' "$AGE_IDENTITY_PATH" "$key_state" >&2
      printf "Run 'host-setup age-key' first, ensure %s matches its public key, then retry.\n" "$enrollment_file" >&2
      return 1
      ;;
  esac

  if ! jq -e --arg host "$HOST_NAME" --arg key "$public_key" '.hosts[$host] == $key' >/dev/null <<<"$enrollment_json"; then
    printf 'host-setup-fastmail: %s does not match the public key for %s in %s\n' "$AGE_IDENTITY_PATH" "$HOST_NAME" "$enrollment_file" >&2
    return 1
  fi
}

run_rekey() {
  local flake_dir="$1"
  local rules_dir="$2"
  local rules_file="$3"
  local enrollment_file="$4"
  local identity_path="$5"

  if [[ -n "$identity_path" && ! -r "$identity_path" ]]; then
    printf 'host-setup-fastmail: cannot read identity key: %s\n' "$identity_path" >&2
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
    rekey_recipients[idx]="$(load_recipients "$rules_file" "$local_file" "$enrollment_file")"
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

  commit_staged_files "$flake_dir" "Rekeyed" true
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
}

run_setup() {
  local flake_dir="$1"
  local rules_dir="$2"
  local rules_file="$3"
  local notify_age="$4"
  local mail_age="$5"
  local enrollment_file="$6"
  local force="$7"
  local scope="$8"

  if [[ ( "$scope" == "notify" && ! -s "$mail_age" ) || ( "$scope" == "mail" && ! -s "$notify_age" ) ]]; then
    printf 'host-setup-fastmail: scoped setup requires the sibling ciphertext. Run full setup first.\n' >&2
    return 1
  fi

  if [[ "$force" == "false" && "$scope" == "both" ]]; then
    if [[ -s "$notify_age" && -s "$mail_age" && -r "$NOTIFY_SECRET_PATH" && -s "$NOTIFY_SECRET_PATH" && -r "$MAIL_SECRET_PATH" && -s "$MAIL_SECRET_PATH" ]]; then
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
    if [[ "$force" == "true" || "$scope" == "notify" || ! -e "$notify_age" ]]; then
      targets+=("fastmail-jmap-notify.age")
      labels+=("JMAP notify (Mail read-only)")
    fi
  fi
  if [[ "$scope" == "both" || "$scope" == "mail" ]]; then
    if [[ "$force" == "true" || "$scope" == "mail" || ! -e "$mail_age" ]]; then
      targets+=("fastmail-jmap-mail.age")
      labels+=("JMAP mail (Mail + Submission)")
    fi
  fi

  # Validate recipient lists for every target before prompting for any secret token.
  local -a target_recipients=()
  local idx=0
  for idx in "${!targets[@]}"; do
    if [[ "$force" != true && -e "$rules_dir/${targets[$idx]}" ]]; then
      printf 'host-setup-fastmail: use --force to overwrite %s\n' "${targets[$idx]}" >&2
      return 1
    fi
    target_recipients[idx]="$(load_recipients "$rules_file" "${targets[$idx]}" "$enrollment_file")"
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

  commit_staged_files "$flake_dir" "Encrypted" "$force"
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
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

  local enrollment_json=""
  enrollment_json="$(eval_enrollment_json "$enrollment_file")" || return 1

  local target
  for target in "$notify_age" "$mail_age"; do
    if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
      printf 'host-setup-fastmail: unsafe ciphertext destination %s\n' "$target" >&2
      return 1
    fi
    if [[ -e "$target" && ! -s "$target" && "$force" != true ]]; then
      if [[ "$mode" == "rekey" ]]; then
        printf "host-setup-fastmail: empty ciphertext %s cannot be rekeyed; run 'host-setup fastmail --force' to re-encrypt tokens.\n" "$target" >&2
      else
        printf 'host-setup-fastmail: empty ciphertext %s requires --force\n' "$target" >&2
      fi
      return 1
    fi
  done
  if [[ -z "$identity_path" ]]; then
    verify_host_identity "$enrollment_file" "$enrollment_json"
  fi

  case "$mode" in
    rekey) run_rekey "$flake_dir" "$rules_dir" "$rules_file" "$enrollment_file" "$identity_path" ;;
    setup) run_setup "$flake_dir" "$rules_dir" "$rules_file" "$notify_age" "$mail_age" "$enrollment_file" "$force" "$scope" ;;
  esac
}

main "$@"
