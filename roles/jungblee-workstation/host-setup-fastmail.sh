# host-setup: Encrypt and verify agenix Fastmail JMAP tokens for workstations
usage() {
  cat <<EOF
Usage: host-setup-fastmail [--force] [--notify-only | --mail-only]
       host-setup-fastmail --status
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

encrypt_args=()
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

# Both ciphertexts must use the same enrollment, even if someone edits the
# checkout while we are prompting. Nix evaluates both rules in one snapshot.
eval_enrollment_json() {
  nix-instantiate --json --eval --strict \
    --argstr policy "$policy_file" --argstr dir "$1" \
    -E '{ policy, dir }:
      let
        p = import (/. + policy);
        enrollment = import (/. + dir + "/fastmail-enrollment.nix");
        rules = import (/. + dir + "/fastmail-agenix-rules.nix");
      in
        if !p.validEnrollment enrollment then
          throw ("invalid host keys or independent age1 recovery keys in " + dir + "/fastmail-enrollment.nix")
        else if !p.validRules enrollment rules then
          throw "both Fastmail recipient lists must match the enrolled host and recovery keys"
        else {
          inherit (enrollment) hosts;
          recipients = p.recipients enrollment;
        }'
}

runtime_token_present() {
  # agenix may expose the active generation through a symlink.
  [[ -f "$1" && -r "$1" && -s "$1" ]]
}

ciphertext_state() {
  if [[ -L "$1" || ( -e "$1" && ! -f "$1" ) ]]; then
    echo unsafe
  elif [[ ! -e "$1" ]]; then
    echo missing
  elif [[ ! -s "$1" ]]; then
    echo empty
  else
    echo present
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

sync_jj_state() {
  local flake_dir="$1"
  if [[ -d "$flake_dir/.jj" ]] && command -v jj >/dev/null 2>&1; then
    (cd "$flake_dir" && jj --no-pager status >/dev/null)
  fi
}

# Pipe either a prompt or a decryption straight to age. With pipefail, a
# failed producer aborts the pair even if age successfully encrypts its EOF.
stage_ciphertext() {
  local target="$1" tmp
  shift
  tmp="$(mktemp "${target%/*}/.${target##*/}.XXXXXX")"
  staged_files+=("$tmp")
  staged_targets+=("$target")
  "$@" | age "${encrypt_args[@]}" -o "$tmp"
  chmod 0644 "$tmp"
}

commit_staged_files() {
  local flake_dir="$1"
  local verb="$2"
  local overwrite="$3"
  local idx target backup
  local -a move_args=(-fT)
  if [[ "$overwrite" != true ]]; then
    move_args=(-T --update=none-fail)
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
  printf '\nNext:\n  nh os switch\n  host-setup fastmail --status\n'
}

run_status() {
  local rules_dir="$1"
  local notify_age="$2"
  local mail_age="$3"
  local enrollment_file="$rules_dir/fastmail-enrollment.nix"

  local live_enrolled="unknown"
  if [[ -f "$enrollment_file" ]] && command -v nix-instantiate >/dev/null 2>&1; then
    local enrollment_json=""
    if enrollment_json="$(eval_enrollment_json "$rules_dir")"; then
      if jq -e --arg host "$HOST_NAME" '.hosts | has($host)' >/dev/null <<<"$enrollment_json"; then
        live_enrolled="true"
      else
        live_enrolled="false"
      fi
    fi
  fi

  local notify_age_state mail_age_state
  if [[ ! -d "$rules_dir" ]]; then
    notify_age_state="unknown (repo dir absent: $rules_dir)"
    mail_age_state="$notify_age_state"
  else
    notify_age_state="$(ciphertext_state "$notify_age")"
    mail_age_state="$(ciphertext_state "$mail_age")"
  fi

  local notify_runtime="missing" mail_runtime="missing"
  runtime_token_present "$NOTIFY_SECRET_PATH" && notify_runtime="present"
  runtime_token_present "$MAIL_SECRET_PATH" && mail_runtime="present"

  printf 'Host: %s (enrolled in build: %s, repo enrollment: %s)\n' "$HOST_NAME" "$HOST_ENROLLED" "$live_enrolled"
  printf 'Repo secret fastmail-jmap-notify.age: %s (%s)\n' "$notify_age_state" "$notify_age"
  printf 'Repo secret fastmail-jmap-mail.age:   %s (%s)\n' "$mail_age_state" "$mail_age"
  printf 'Runtime notify token: %s (%s)\n' "$notify_runtime" "$NOTIFY_SECRET_PATH"
  printf 'Runtime mail token:   %s (%s)\n' "$mail_runtime" "$MAIL_SECRET_PATH"

  if [[ ! -d "$rules_dir" ]]; then
    printf "\nNext: set NH_FLAKE to your nixconf checkout (missing %s) and re-run 'host-setup fastmail --status'.\n" \
      "$rules_dir"
  elif [[ "$live_enrolled" == "unknown" ]]; then
    printf "\nNext: verify the enrollment and agenix rules in %s with nix-instantiate, then re-run 'host-setup fastmail --status'.\n" \
      "$rules_dir"
  elif [[ "$live_enrolled" == "false" ]]; then
    printf "\nNext: run 'host-setup age-key' on %s, add '%s = \"age1...\";' to %s, then rekey and nh os switch.\n" \
      "$HOST_NAME" "$HOST_NAME" "$enrollment_file"
  elif [[ "$notify_age_state" == unsafe || "$mail_age_state" == unsafe ]]; then
    printf "\nNext: inspect the unsafe ciphertext paths above. Each must be a regular file, never a symlink.\n"
  elif [[ "$notify_age_state" == empty || "$mail_age_state" == empty ]]; then
    printf "\nNext: restore the empty ciphertext from backup or run 'host-setup fastmail --force' to replace both tokens.\n"
  elif [[ "$notify_age_state" == missing || "$mail_age_state" == missing ]]; then
    printf "\nNext: run 'host-setup fastmail' to encrypt missing tokens, then 'nh os switch'.\n"
  elif [[ "$HOST_ENROLLED" != "true" ]]; then
    printf "\nNext: run 'nh os switch' so this build enrolls %s with the repo Fastmail secrets.\n" \
      "$HOST_NAME"
  elif [[ "$notify_runtime" != present || "$mail_runtime" != present ]]; then
    printf "\nNext: run 'nh os switch' to decrypt both tokens to %s and %s.\n" \
      "$NOTIFY_SECRET_PATH" "$MAIL_SECRET_PATH"
  else
    return 0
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

  local age_key_bin="${HOST_SETUP_AGE_KEY_BIN:-host-setup-age-key}"
  if ! command -v "$age_key_bin" >/dev/null 2>&1; then
    printf 'host-setup-fastmail: %s is required on PATH.\n' "$age_key_bin" >&2
    return 1
  fi

  # Delegate root identity inspection (symlink directory/file guards, classic X25519
  # recipient check, and single-sudo probing) to host-setup-age-key.
  local public_key=""
  if ! public_key="$("$age_key_bin" --public-key)"; then
    return 1
  fi
  if [[ -z "$public_key" ]]; then
    printf 'host-setup-fastmail: %s --public-key returned no key for %s.\n' "$age_key_bin" "$AGE_IDENTITY_PATH" >&2
    return 1
  fi

  if ! jq -e --arg host "$HOST_NAME" --arg key "$public_key" '.hosts[$host] == $key' >/dev/null <<<"$enrollment_json"; then
    printf 'host-setup-fastmail: %s does not match the public key for %s in %s\n' "$AGE_IDENTITY_PATH" "$HOST_NAME" "$enrollment_file" >&2
    return 1
  fi
}

encrypt_tokens() {
  local flake_dir="$1" notify_age="$2" mail_age="$3" force="$4" scope="$5"

  if [[ ( "$scope" == "notify" && ! -s "$mail_age" ) || ( "$scope" == "mail" && ! -s "$notify_age" ) ]]; then
    printf 'host-setup-fastmail: scoped setup requires the sibling ciphertext. Run full setup first.\n' >&2
    return 1
  fi

  if [[ "$force" == "false" && "$scope" == "both" ]]; then
    if [[ -s "$notify_age" && -s "$mail_age" ]] && runtime_token_present "$NOTIFY_SECRET_PATH" && runtime_token_present "$MAIL_SECRET_PATH"; then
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

  local target label
  for target in "$notify_age" "$mail_age"; do
    if [[ "$target" == "$notify_age" ]]; then
      [[ "$scope" != mail ]] || continue
      label="JMAP notify (Mail read-only)"
    else
      [[ "$scope" != notify ]] || continue
      label="JMAP mail (Mail + Submission)"
    fi
    if [[ "$force" != true && -e "$target" ]]; then
      [[ "$scope" != both ]] || continue
      printf 'host-setup-fastmail: use --force to overwrite %s\n' "$target" >&2
      return 1
    fi

    stage_ciphertext "$target" read_token "$label"
  done

  commit_staged_files "$flake_dir" "Encrypted" "$force"
}

rekey_tokens() {
  local flake_dir="$1" notify_age="$2" mail_age="$3" identity_path="$4"

  local -a decrypt=(sudo "$(command -v age)" -d -i "$AGE_IDENTITY_PATH")
  if [[ -n "$identity_path" ]]; then
    if [[ ! -r "$identity_path" ]]; then
      printf 'host-setup-fastmail: cannot read identity key: %s\n' "$identity_path" >&2
      return 1
    fi
    decrypt=(age -d -i "$identity_path")
  fi

  local target
  for target in "$notify_age" "$mail_age"; do
    stage_ciphertext "$target" "${decrypt[@]}" "$target"
  done
  commit_staged_files "$flake_dir" "Rekeyed" true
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
    run_status "$rules_dir" "$notify_age" "$mail_age"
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

  # Serialize writers through rollback. A second rotation must never replace
  # the backups or interleave its two renames with this one.
  exec 9<"$rules_dir"
  if ! flock -n 9; then
    printf 'host-setup-fastmail: another setup is running in %s\n' "$rules_dir" >&2
    return 1
  fi
  local enrollment_json
  enrollment_json="$(eval_enrollment_json "$rules_dir")" || return 1

  local target state
  for target in "$notify_age" "$mail_age"; do
    state="$(ciphertext_state "$target")"
    if [[ "$state" == unsafe ]]; then
      printf 'host-setup-fastmail: unsafe ciphertext destination %s\n' "$target" >&2
      return 1
    fi
    if [[ "$mode" == rekey && "$state" == missing ]]; then
      printf 'host-setup-fastmail: missing %s to rekey.\n' "$target" >&2
      return 1
    fi
    if [[ "$state" == empty && "$force" != true ]]; then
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

  local recipients key
  recipients="$(jq -er '.recipients[]' <<<"$enrollment_json")"
  while IFS= read -r key; do
    encrypt_args+=(-r "$key")
  done <<<"$recipients"
  if ! age "${encrypt_args[@]}" </dev/null >/dev/null; then
    printf 'host-setup-fastmail: invalid age recipient in %s\n' "$enrollment_file" >&2
    return 1
  fi

  if [[ "$mode" == rekey ]]; then
    rekey_tokens "$flake_dir" "$notify_age" "$mail_age" "$identity_path"
  else
    encrypt_tokens "$flake_dir" "$notify_age" "$mail_age" "$force" "$scope"
  fi
}

main "$@"
