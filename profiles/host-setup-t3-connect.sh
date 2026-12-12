# host-setup: Link this host's T3 backend to T3 Connect for desktop and mobile access
umask 0077

usage() {
  cat <<EOF
Usage: host-setup-t3-connect [--status] [--headless] [--force]

Check or link this host ($HOST_NAME) to T3 Connect so it appears in T3 Code
desktop and mobile clients under your T3 Connect account.

Options:
  --status    Check t3code.service and T3 Connect reachability without prompting
  --headless  Pass --headless to 't3 connect link' (sign in via URL + code)
  --force     Re-run 't3 connect link' even when already linked
  -h, --help  Show this help
EOF
}

mode="setup"
headless=false
force=false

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
    --headless)
      headless=true
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    *)
      printf 'host-setup-t3-connect: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && ( "$force" == "true" || "$headless" == "true" ) ]]; then
  printf 'host-setup-t3-connect: --status cannot be combined with --force or --headless\n' >&2
  exit 2
fi

service_state() {
  local state=""
  if state="$(timeout --signal=KILL "$1" systemctl --user is-active t3code.service 2>/dev/null)" && [[ "$state" == active ]]; then
    printf 'active\n'
  else
    case "$state" in
      inactive|failed|activating|deactivating|reloading) printf '%s\n' "$state" ;;
      *) printf 'unobservable\n' ;;
    esac
  fi
}

fetch_status_json() {
  local raw=""
  raw="$(timeout --signal=KILL "$1" "$T3_BIN" connect status --base-dir "$T3_STATE" --json </dev/null)" || return 1
  # T3 emits null when it didn't run a reachability check, including publish_only.
  if ! jq -ces '
    select(length == 1) | .[0] | select(
      type == "object"
      and ([.desired, .authenticated, .linked, .revoked] | all(type == "boolean"))
      and (.linkMode == "managed" or .linkMode == "publish_only")
      and (.relayClient.status | . == "available" or . == "missing" or . == "unsupported")
      and has("reachability")
      and (.reachability == null or (.reachability.status | . == "reachable" or . == "unreachable"))
      and (.relayUrl == null or (.relayUrl | type == "string" and (contains("\u0000") | not)))
    )
  ' 2>/dev/null <<<"$raw"; then
    printf 'host-setup-t3-connect: t3 connect status returned malformed JSON.\n' >&2
    return 1
  fi
}

is_linked_json() {
  jq -e '.desired and .authenticated and .linked and (.revoked | not)' >/dev/null <<<"$1"
}

is_healthy_json() {
  [[ -n "$1" ]] && is_linked_json "$1" && jq -e '
    .relayClient.status == "available"
    and (.reachability.status == "reachable" or .linkMode == "publish_only")
  ' >/dev/null <<<"$1"
}

print_status() {
  local svc_state="$1" json="$2"
  printf 'host:      %s\n' "$HOST_NAME"
  printf 'service:   t3code.service (%s)\n' "$svc_state"
  if [[ -z "$json" ]]; then
    printf 'connect:   unobservable (t3 connect status failed)\n'
    return 1
  fi
  jq -r '
    "connect:   linked=\(.linked) desired=\(.desired) auth=\(.authenticated) revoked=\(.revoked) mode=\(.linkMode)",
    "relay:     \(if (.relayUrl // "") == "" then "not provisioned" else .relayUrl end) (client=\(.relayClient.status))",
    "reach:     \(.reachability.status // "none")"
  ' <<<"$json"
  if [[ "$svc_state" != active ]] || ! is_healthy_json "$json"; then
    printf "\nNext: run 'host-setup t3-connect' to link %s to T3 Connect.\n" "$HOST_NAME"
    return 1
  fi
}

finish_after_restart() {
  local deadline remaining json="" svc_state="unobservable"
  printf 'Restarting t3code.service to activate T3 Connect...\n'
  if ! systemctl --user restart t3code.service; then
    printf 'host-setup-t3-connect: could not restart t3code.service (restart it manually once your user systemd session is reachable).\n' >&2
    exit 1
  fi

  deadline=$((SECONDS + 15))
  while (( (remaining = deadline - SECONDS) > 0 )); do
    svc_state="$(service_state "$remaining")"
    remaining=$((deadline - SECONDS))
    if (( remaining <= 0 )); then
      json=""
      break
    fi
    json="$(fetch_status_json "$remaining" 2>/dev/null)" || json=""
    if [[ "$svc_state" == active ]] && is_healthy_json "$json"; then
      print_status "$svc_state" "$json"
      exit 0
    fi
    if (( SECONDS < deadline )); then sleep 1; fi
  done
  printf 'host-setup-t3-connect: timed out after 15s waiting for t3code.service and T3 Connect to become healthy.\n' >&2
  print_status "$svc_state" "$json"
  exit 1
}

if [[ "$mode" == "status" ]]; then
  current_json="$(fetch_status_json 15)" || current_json=""
  print_status "$(service_state 15)" "$current_json" || exit 1
  exit 0
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-t3-connect: run as %s without sudo so T3 Connect credentials stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if ! current_json="$(fetch_status_json 15)"; then
  printf "host-setup-t3-connect: cannot determine current T3 Connect state.\n" >&2
  exit 1
fi
if [[ "$force" == "false" ]] && is_linked_json "$current_json"; then
  service="$(service_state 15)"
  if [[ "$service" == active ]] && is_healthy_json "$current_json"; then
    print_status "$service" "$current_json"
    printf '\nT3 Connect is already active for %s (use --force to re-link).\n' "$HOST_NAME"
    exit 0
  fi
  finish_after_restart
fi

link_args=(connect link --base-dir "$T3_STATE")
if [[ "$headless" == "true" ]]; then
  link_args+=(--headless)
fi

"$T3_BIN" "${link_args[@]}"
finish_after_restart
