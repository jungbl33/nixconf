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
  if systemctl --user is-active --quiet t3code.service 2>/dev/null; then
    printf 'active\n'
    return 0
  fi
  local raw_state=""
  raw_state="$(systemctl --user is-active t3code.service 2>&1 || true)"
  raw_state="${raw_state%%$'\n'*}"
  case "$raw_state" in
    inactive|failed|activating|deactivating|reloading)
      printf '%s\n' "$raw_state"
      ;;
    *)
      printf 'unobservable (%s)\n' "${raw_state:-no user bus}"
      ;;
  esac
  return 1
}

service_active() {
  systemctl --user is-active --quiet t3code.service 2>/dev/null
}

fetch_status_json() {
  local raw=""
  if ! raw="$("$T3_BIN" connect status --base-dir "$T3_STATE" --json </dev/null)"; then
    return 1
  fi
  if [[ -z "$raw" ]] || ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$raw"; then
    printf 'host-setup-t3-connect: t3 connect status returned malformed JSON.\n' >&2
    return 1
  fi
  printf '%s\n' "$raw"
}

is_linked_json() {
  local json="$1"
  [[ -n "$json" ]] && jq -e '
    type == "object"
    and .desired == true
    and .authenticated == true
    and .linked == true
    and .revoked == false
  ' >/dev/null 2>&1 <<<"$json"
}

is_healthy_json() {
  local json="$1"
  is_linked_json "$json" && jq -e '
    (.relayClient.status // "") == "available"
    and ((.reachability.status // "") == "reachable" or (.linkMode // "") == "publish-only")
  ' >/dev/null 2>&1 <<<"$json"
}

print_status() {
  local ok=0 svc_state="inactive" json=""
  local desired="" authenticated="" linked="" revoked=""
  local relay_url="" relay_client="" reach="" link_mode=""

  if ! svc_state="$(service_state)"; then
    ok=1
  fi

  printf 'host:      %s\n' "$HOST_NAME"
  printf 'service:   t3code.service (%s)\n' "$svc_state"

  if ! json="$(fetch_status_json)"; then
    printf 'connect:   unobservable (t3 connect status failed)\n'
    return 1
  fi

  {
    IFS= read -r -d '' desired
    IFS= read -r -d '' authenticated
    IFS= read -r -d '' linked
    IFS= read -r -d '' revoked
    IFS= read -r -d '' relay_url
    IFS= read -r -d '' relay_client
    IFS= read -r -d '' reach
    IFS= read -r -d '' link_mode
  } < <(
    jq -j '
      def non_empty($fb): if . == null or . == "" then $fb else tostring end;
      [
        (.desired // false | tostring),
        (.authenticated // false | tostring),
        (.linked // false | tostring),
        (.revoked // false | tostring),
        (.relayUrl | non_empty("not provisioned")),
        (.relayClient.status | non_empty("unknown")),
        (.reachability.status | non_empty("none")),
        (.linkMode | non_empty("unknown"))
      ] | map(. + "\u0000") | add
    ' <<<"$json"
  )

  printf 'connect:   linked=%s desired=%s auth=%s revoked=%s mode=%s\n' \
    "$linked" "$desired" "$authenticated" "$revoked" "$link_mode"
  printf 'relay:     %s (client=%s)\n' "$relay_url" "$relay_client"
  printf 'reach:     %s\n' "$reach"

  if ! is_healthy_json "$json"; then
    ok=1
  fi

  if [[ "$ok" -ne 0 ]]; then
    printf "\nNext: run 'host-setup t3-connect' to link %s to T3 Connect.\n" "$HOST_NAME"
  fi
  return "$ok"
}

restart_and_wait() {
  local wait_secs=15 i=0 json=""

  printf 'Restarting t3code.service to activate T3 Connect...\n'
  if ! systemctl --user restart t3code.service; then
    printf 'host-setup-t3-connect: could not restart t3code.service (restart it manually once your user systemd session is reachable).\n' >&2
    return 1
  fi

  while [[ "$i" -le "$wait_secs" ]]; do
    json="$(fetch_status_json 2>/dev/null)" || json=""
    if service_active && is_healthy_json "$json"; then
      return 0
    fi
    if [[ "$i" -lt "$wait_secs" ]]; then
      sleep 1
    fi
    i=$((i + 1))
  done
  printf 'host-setup-t3-connect: timed out after %ss waiting for t3code.service and T3 Connect to become healthy.\n' "$wait_secs" >&2
  return 1
}

finish_after_restart() {
  local restart_rc=0 status_rc=0
  restart_and_wait || restart_rc=$?
  print_status || status_rc=$?
  if [[ "$status_rc" -ne 0 ]]; then
    exit "$status_rc"
  fi
  exit "$restart_rc"
}

if [[ "$mode" == "status" ]]; then
  rc=0
  print_status || rc=$?
  exit "$rc"
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-t3-connect: run as %s without sudo so T3 Connect credentials stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$force" == "false" ]]; then
  if ! current_json="$(fetch_status_json)"; then
    printf "host-setup-t3-connect: cannot determine current T3 Connect state (use --force to link anyway).\n" >&2
    exit 1
  fi
  if is_linked_json "$current_json"; then
    if service_active && is_healthy_json "$current_json"; then
      print_status
      printf '\nT3 Connect is already active for %s (use --force to re-link).\n' "$HOST_NAME"
      exit 0
    fi
    finish_after_restart
  fi
fi

link_args=(connect link --base-dir "$T3_STATE")
if [[ "$headless" == "true" ]]; then
  link_args+=(--headless)
fi

"$T3_BIN" "${link_args[@]}"
finish_after_restart
