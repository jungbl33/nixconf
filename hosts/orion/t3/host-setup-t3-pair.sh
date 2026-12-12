# host-setup: Create a temporary T3 Code pairing link for Orion recovery access
umask 0077

usage() {
  cat <<EOF
Usage: host-setup-t3-pair [--status] [<t3-orion-pair args...>]

Create a 15-minute T3 Code pairing token/URL for Orion (default --base-url
http://127.0.0.1:$LISTEN_PORT), or inspect service and tunnel status.

Options:
  --status    Inspect t3code user unit, Connect tunnel status, and forward hint
  -h, --help  Show this help and SSH port-forwarding instructions

Recovery pairing steps:
  1. From client: ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:$LISTEN_PORT:127.0.0.1:$LISTEN_PORT orion
  2. On Orion:    host-setup-t3-pair
  3. Open the returned URL in the client while the SSH forward is active.
  (If rebooted without auto-unlock: pipe the login keyring password into t3-orion-unlock-keyring over SSH via stdin; see docs/t3-operations.md.)
EOF
}

want_help=false
want_status=false
for arg in "$@"; do
  case "$arg" in
    -h|--help) want_help=true ;;
    --status) want_status=true ;;
  esac
done

if [[ "$want_help" == "true" ]]; then
  if [[ $# -gt 1 ]]; then
    printf 'host-setup-t3-pair: unexpected arguments with -h/--help\n' >&2
    usage >&2
    exit 2
  fi
  usage
  exit 0
fi

if [[ "$want_status" == "true" && $# -gt 1 ]]; then
  printf 'host-setup-t3-pair: --status cannot be combined with other arguments\n' >&2
  usage >&2
  exit 2
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-t3-pair: run as %s without sudo so pairing state stays user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$want_status" == "true" ]]; then
  rc=0
  if ! systemctl --user is-active --quiet t3code.service; then
    rc=1
  fi
  systemctl --user status t3code.service --no-pager || true
  "$T3_BIN" connect status --base-dir "$T3_STATE" || rc=$?
  printf '\nSSH forward command from workstation:\n'
  printf '  ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:%s:127.0.0.1:%s orion\n' "$LISTEN_PORT" "$LISTEN_PORT"
  exit "$rc"
fi

has_base_url=false
for arg in "$@"; do
  case "$arg" in
    --base-url|--base-url=*)
      has_base_url=true
      break
      ;;
  esac
done

printf 'Ensure SSH forwarding is open on your client if pairing remotely:\n'
printf '  ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:%s:127.0.0.1:%s orion\n\n' "$LISTEN_PORT" "$LISTEN_PORT"

if [[ "$has_base_url" == "true" ]]; then
  exec "$T3_PAIR_BIN" "$@"
else
  exec "$T3_PAIR_BIN" --base-url "http://127.0.0.1:$LISTEN_PORT" "$@"
fi
