# host-setup: Enroll the 1Password CLI account on Orion
usage() {
  cat <<'EOF'
Usage: host-setup-onepassword [--status] [--force] [-- <op account add args...>]

Enroll the 1Password CLI account on headless Orion so op-login and api42 can resolve
secret references interactively.

Options:
  --status    Check currently enrolled 1Password CLI accounts
  --force     Run 'op account add' even if an account is already configured
  -h, --help  Show this help and post-setup workflow

After enrolling:
  op-login    # in Nushell: caches OP_SESSION_* for the current shell
  api42       # resolves Winter secret references and runs 42 API report
EOF
}

mode="setup"
force=false
saw_double_dash=false
extra_args=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --status)
      mode="status"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    --)
      saw_double_dash=true
      shift
      extra_args+=("$@")
      break
      ;;
    *)
      printf 'host-setup-onepassword: unknown argument: %s (use -- to forward op account add flags)\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && ( "$force" == "true" || "$saw_double_dash" == "true" ) ]]; then
  printf 'host-setup-onepassword: --status cannot be combined with --force or extra arguments\n' >&2
  exit 2
fi

if [[ "$mode" != "status" && "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-onepassword: run as %s without sudo so 1Password CLI state stays user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

op_err_file="$(mktemp)"
trap 'rm -f -- "$op_err_file"' EXIT
read_accounts() {
  local op_rc=0 op_err
  accounts_json="$(op account list --format=json 2>"$op_err_file")" || op_rc=$?
  if [[ "$op_rc" -ne 0 ]]; then
    op_err="$(<"$op_err_file")"
    printf 'host-setup-onepassword: op account list failed (exit %s)%s\n' \
      "$op_rc" "${op_err:+: $op_err}" >&2
    exit 1
  fi
  if [[ -z "$accounts_json" ]]; then
    accounts_json='[]'
  elif ! printf '%s\n' "$accounts_json" | jq -e 'type == "array"' >/dev/null 2>&1; then
    printf 'host-setup-onepassword: unexpected JSON from op account list.\n' >&2
    exit 1
  fi
  account_count="$(printf '%s\n' "$accounts_json" | jq 'length')"
  has_my="$(printf '%s\n' "$accounts_json" | jq -r 'any(.[]; .shorthand == "my")')"
}
read_accounts

if [[ "$mode" == "status" ]]; then
  printf "Enrolled 1Password CLI accounts: %s (shorthand 'my': %s)\n" "$account_count" "$has_my"
  if [[ "$account_count" -gt 0 ]]; then
    printf '%s\n' "$accounts_json" | jq -r '.[] | "  - \(.shorthand // "-") (\(.url // "-"), \(.email // "-"))"'
  fi
  if [[ "$has_my" == "true" ]]; then
    exit 0
  fi
  printf "Run 'host-setup-onepassword' to enroll account 'my'.\n"
  exit 1
fi

if [[ "$has_my" == "true" && "$force" == "false" && ${#extra_args[@]} -eq 0 ]]; then
  printf "1Password CLI account 'my' is already enrolled (%s total account(s)):\n" "$account_count"
  printf '%s\n' "$accounts_json" | jq -r '.[] | "  - \(.shorthand // "-") (\(.url // "-"), \(.email // "-"))"'
  printf "\nRun 'host-setup-onepassword --force' to add another, or in Nushell run:\n"
  printf '  op-login\n  api42\n'
  exit 0
fi

op account add "${extra_args[@]}"
read_accounts
if [[ "$has_my" != "true" ]]; then
  printf "host-setup-onepassword: enrollment did not register account shorthand 'my'.\n" >&2
  exit 1
fi
printf '\nNext in Nushell:\n  op-login\n  api42\n'
