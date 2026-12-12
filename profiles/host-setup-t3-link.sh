# host-setup: Link and verify T3 Code peer environments across the fleet
umask 0077

peer_url() {
  printf 'https://t3.%s.%s\n' "$1" "$DOMAIN_SUFFIX"
}

self_url="$(peer_url "$HOST_NAME")"
read -r -a fleet_peers <<<"$PEERS"

usage() {
  cat <<EOF
Usage: host-setup-t3-link [--status [--strict]] [--force] [--access <mode>] [peer...]
       host-setup-t3-link --code [--ttl <duration>] [--label <label>]
       host-setup-t3-link --from <file|-> [--access <mode>]
       host-setup-t3-link --unlink <peer>

Link this host ($HOST_NAME, $self_url) with its fleet peers:
  ${fleet_peers[*]}

Options:
  --status            Inspect local T3 listener and link state for all fleet peers
  --strict            With --status, fail if any peer is offline/unreachable (requires --status)
  --code              Mint a pairing code on this host and print '<url> <code>'
  --ttl <duration>    Pairing code TTL for --code (default: 15m)
  --label <label>     Label for --code (default: t3-link)
  --access <mode>     Peer agent access: read-only, approval-required, auto-accept-edits,
                      auto, or full-access (default: full-access)
  --from <file|->     Batch-link lines of '<url> <code>' from a file or stdin
  --unlink <peer>     Unlink one peer environment by hostname
  --force             Re-link peers that are already linked
  -h, --help          Show this help

Typical 2-step workflow between peers:
  1. On peer host:  host-setup t3-link --code --label $HOST_NAME
  2. Here:          host-setup t3-link <peer>    (workstations auto-mint from orion over SSH)
EOF
}

valid_peer() {
  local candidate="$1" p=""
  for p in "${fleet_peers[@]}"; do
    if [[ "$p" == "$candidate" ]]; then
      return 0
    fi
  done
  return 1
}

valid_access() {
  case "$1" in
    read-only|approval-required|auto-accept-edits|auto|full-access) return 0 ;;
    *) return 1 ;;
  esac
}

set_mode() {
  local next_mode="$1" flag="$2"
  if [[ "$mode" != "setup" && "$mode" != "$next_mode" ]]; then
    printf 'host-setup-t3-link: %s cannot be combined with other actions\n' "$flag" >&2
    exit 2
  fi
  mode="$next_mode"
}

require_value() {
  local flag="$1" count="$2" value="${3-}"
  if [[ "$count" -lt 2 || -z "$value" ]]; then
    printf 'host-setup-t3-link: missing or empty value for %s\n' "$flag" >&2
    exit 2
  fi
}

link_peer_with_code() {
  local url="$1" pairing_code="$2"
  "$T3_BIN" --log-level warn environment link \
    --base-dir "$T3_STATE" \
    "$url" \
    --pairing-code "$pairing_code" \
    --access "$access"
}

mode="setup"
strict=false
force=false
ttl=""
label=""
access=""
from_path=""
unlink_peer=""
target_peers=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --status)
      set_mode "status" "--status"
      shift
      ;;
    --strict)
      strict=true
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    --code)
      set_mode "code" "--code"
      shift
      ;;
    --ttl)
      require_value "--ttl" "$#" "${2-}"
      ttl="$2"
      shift 2
      ;;
    --label)
      require_value "--label" "$#" "${2-}"
      label="$2"
      shift 2
      ;;
    --access)
      require_value "--access" "$#" "${2-}"
      access="$2"
      if ! valid_access "$access"; then
        printf 'host-setup-t3-link: invalid --access mode: %s\n' "$access" >&2
        exit 2
      fi
      shift 2
      ;;
    --from)
      require_value "--from" "$#" "${2-}"
      if [[ -n "$from_path" ]]; then
        printf 'host-setup-t3-link: --from cannot be specified more than once\n' >&2
        exit 2
      fi
      set_mode "from" "--from"
      from_path="$2"
      shift 2
      ;;
    --unlink)
      require_value "--unlink" "$#" "${2-}"
      if [[ -n "$unlink_peer" ]]; then
        printf 'host-setup-t3-link: --unlink cannot be specified more than once\n' >&2
        exit 2
      fi
      set_mode "unlink" "--unlink"
      unlink_peer="$2"
      shift 2
      ;;
    -*)
      printf 'host-setup-t3-link: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if ! valid_peer "$1"; then
        printf "host-setup-t3-link: unknown peer '%s' (expected one of: %s)\n" "$1" "${fleet_peers[*]}" >&2
        exit 2
      fi
      target_peers+=("$1")
      shift
      ;;
  esac
done

if [[ "$strict" == "true" && "$mode" != "status" ]]; then
  printf 'host-setup-t3-link: --strict is only valid with --status\n' >&2
  exit 2
fi
if [[ "$force" == "true" && "$mode" != "setup" ]]; then
  printf 'host-setup-t3-link: --force is only valid in default link mode\n' >&2
  exit 2
fi
if [[ ( -n "$ttl" || -n "$label" ) && "$mode" != "code" ]]; then
  printf 'host-setup-t3-link: --ttl and --label are only valid with --code\n' >&2
  exit 2
fi
if [[ -n "$access" && "$mode" != "setup" && "$mode" != "from" ]]; then
  printf 'host-setup-t3-link: --access is only valid in default link mode or with --from\n' >&2
  exit 2
fi
if [[ "$mode" != "setup" && ${#target_peers[@]} -gt 0 ]]; then
  printf 'host-setup-t3-link: positional peers can only be used in default link mode\n' >&2
  exit 2
fi
if [[ "$mode" == "unlink" ]] && ! valid_peer "$unlink_peer"; then
  printf "host-setup-t3-link: unknown peer '%s' for --unlink (expected one of: %s)\n" "$unlink_peer" "${fleet_peers[*]}" >&2
  exit 2
fi

ttl="${ttl:-15m}"
label="${label:-t3-link}"
access="${access:-full-access}"

list_links_json() {
  local json=""
  if ! json="$("$T3_BIN" --log-level error environment list --base-dir "$T3_STATE" --json)"; then
    printf 'host-setup-t3-link: failed to query peer environment links\n' >&2
    return 1
  fi
  if [[ -z "$json" ]] || ! jq -e 'type == "array"' >/dev/null <<<"$json"; then
    printf 'host-setup-t3-link: t3 environment list returned invalid JSON\n' >&2
    return 1
  fi
  printf '%s\n' "$json"
}

find_peer_entry_json() {
  local links_json="$1" peer="$2" target_url=""
  target_url="$(peer_url "$peer")"
  jq -c --arg peer "$peer" --arg url "$target_url" '
    first(.[] | select((.label == $peer) or ((.urls // []) | any(. == $url or startswith($url + "/"))))) // empty
  ' <<<"$links_json"
}

listener_active() {
  ss -H -ltn "sport = :$LOCAL_PORT" 2>/dev/null | grep -Fq "127.0.0.1:$LOCAL_PORT"
}

run_status() {
  local -a check_peers=("$@")
  if [[ ${#check_peers[@]} -eq 0 ]]; then
    check_peers=("${fleet_peers[@]}")
  fi

  local ok=0 svc_state="unknown"
  if systemctl --user is-active --quiet t3code.service 2>/dev/null; then
    svc_state="active"
  else
    local raw_state=""
    raw_state="$(systemctl --user is-active t3code.service 2>&1 || true)"
    raw_state="${raw_state%%$'\n'*}"
    case "$raw_state" in
      inactive|failed|activating|deactivating|reloading)
        svc_state="$raw_state"
        ok=1
        ;;
      *)
        svc_state="unobservable (${raw_state:-no user bus})"
        ;;
    esac
  fi

  local listen_state="not listening"
  if listener_active; then
    listen_state="listening"
  else
    ok=1
  fi

  printf 'Local T3 server (%s): %s (127.0.0.1:%s)\n' "$HOST_NAME" "$self_url" "$LOCAL_PORT"
  printf '  t3code.service:    %s\n' "$svc_state"
  printf '  loopback port:     %s\n' "$listen_state"
  printf 'Peer environment links:\n'

  local links_json=""
  if ! links_json="$(list_links_json)"; then
    printf '  [UNOBSERVABLE] peer environment link state unavailable\n'
    return 1
  fi

  local peer="" entry="" p_status="" p_access="" p_expires=""
  for peer in "${check_peers[@]}"; do
    entry="$(find_peer_entry_json "$links_json" "$peer")"
    if [[ -z "$entry" ]]; then
      printf '  %-10s [NOT LINKED] %s\n' "$peer" "$(peer_url "$peer")"
      ok=1
    else
      {
        IFS= read -r -d '' p_status
        IFS= read -r -d '' p_access
        IFS= read -r -d '' p_expires
      } < <(
        jq -j '
          def non_empty($fb): if . == null or . == "" then $fb else tostring end;
          [(.status | non_empty("unknown")), (.access | non_empty("unknown")), (.expiresAt | non_empty("-"))]
          | map(. + "\u0000") | add
        ' <<<"$entry"
      )
      case "$p_status" in
        reachable)
          printf '  %-10s [LINKED (reachable)] access=%s expires=%s\n' "$peer" "$p_access" "$p_expires"
          ;;
        expired)
          printf '  %-10s [EXPIRED] access=%s expired=%s\n' "$peer" "$p_access" "$p_expires"
          ok=1
          ;;
        unreachable)
          printf '  %-10s [LINKED (offline)] access=%s expires=%s\n' "$peer" "$p_access" "$p_expires"
          if [[ "$strict" == "true" ]]; then
            ok=1
          fi
          ;;
        *)
          printf '  %-10s [INVALID (%s)] access=%s expires=%s\n' "$peer" "$p_status" "$p_access" "$p_expires"
          ok=1
          ;;
      esac
    fi
  done

  return "$ok"
}

mint_orion_pairing_code() {
  local target_url="$1" ssh_out="" ssh_rc=0 minted_url="" auto_code="" extra=""
  printf 'Attempting automatic pairing code mint on Orion over SSH...\n' >&2
  ssh_out="$(ssh -o BatchMode=yes -o ConnectTimeout=5 orion \
    "PATH=\"/etc/profiles/per-user/${USER_NAME}/bin:\$PATH\" host-setup-t3-link --code --label '${HOST_NAME}'")" || ssh_rc=$?
  if [[ "$ssh_rc" -ne 0 ]]; then
    printf 'host-setup-t3-link: automatic Orion pairing mint failed (exit %s); falling back to manual paste.\n' "$ssh_rc" >&2
    return 1
  fi
  if [[ "$ssh_out" != *$'\n'* ]]; then
    read -r minted_url auto_code extra <<<"$ssh_out" || true
  fi
  if [[ "$minted_url" == "$target_url" && -n "$auto_code" && -z "$extra" ]]; then
    printf '%s\n' "$auto_code"
    return 0
  fi
  printf 'host-setup-t3-link: unexpected Orion pairing output (expected "%s <code>"): %s\n' "$target_url" "$ssh_out" >&2
  return 1
}

prompt_pairing_code() {
  local peer="$1" target_url="$2" pasted="" tok1="" tok2="" extra=""
  printf '\nOn %s, mint a pairing code with:\n  host-setup t3-link --code --label %s\n' "$peer" "$HOST_NAME" >&2
  if [[ ! -t 0 ]]; then
    printf "Non-interactive input; run interactively or pass 'host-setup t3-link --from -'.\n" >&2
    return 10
  fi
  read -r -p "Paste code for $peer (or '<url> <code>', Enter to skip): " pasted || true
  pasted="${pasted%$'\r'}"
  read -r tok1 tok2 extra <<<"$pasted" || true
  if [[ -z "$tok1" ]]; then
    printf 'Skipped %s.\n' "$peer" >&2
    return 10
  fi
  if [[ -n "$extra" ]]; then
    printf 'host-setup-t3-link: unexpected extra tokens in pasted pairing input for %s.\n' "$peer" >&2
    return 1
  fi
  if [[ -n "$tok2" ]]; then
    if [[ "$tok1" == "$target_url" || "$tok1" == "$target_url/" ]]; then
      printf '%s\n' "$tok2"
      return 0
    fi
    printf "host-setup-t3-link: pasted URL '%s' does not match target peer %s (%s).\n" "$tok1" "$peer" "$target_url" >&2
    return 1
  fi
  if [[ "$tok1" == http://* || "$tok1" == https://* ]]; then
    printf 'host-setup-t3-link: pasted URL without pairing code for %s.\n' "$peer" >&2
    return 1
  fi
  printf '%s\n' "$tok1"
  return 0
}

if [[ "$mode" == "status" ]]; then
  rc=0
  run_status || rc=$?
  exit "$rc"
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-t3-link: run as %s without sudo so T3 links stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

case "$mode" in
  code)
    issued_json="$("$T3_BIN" --log-level error auth pairing create \
      --base-dir "$T3_STATE" \
      --ttl "$ttl" \
      --label "$label" \
      --json)"
    credential="$(jq -er '.credential' <<<"$issued_json")"
    printf '%s %s\n' "$self_url" "$credential"
    exit 0
    ;;
  from)
    "$T3_BIN" --log-level warn environment link \
      --base-dir "$T3_STATE" \
      --access "$access" \
      --from "$from_path"
    run_status || true
    exit 0
    ;;
  unlink)
    if ! links_json="$(list_links_json)"; then
      exit 1
    fi
    entry="$(find_peer_entry_json "$links_json" "$unlink_peer")"
    if [[ -z "$entry" ]]; then
      printf "Peer '%s' is not currently linked.\n" "$unlink_peer"
      exit 0
    fi
    env_id="$(jq -er '.environmentId' <<<"$entry")"
    exec "$T3_BIN" --log-level warn environment unlink --base-dir "$T3_STATE" "$env_id"
    ;;
  setup)
    if ! listener_active; then
      printf 'host-setup-t3-link: local T3 backend is not listening on 127.0.0.1:%s.\n' "$LOCAL_PORT" >&2
      printf "Check 'systemctl --user status t3code.service' first.\n" >&2
      exit 1
    fi

    if [[ ${#target_peers[@]} -eq 0 ]]; then
      target_peers=("${fleet_peers[@]}")
    fi

    if ! links_json="$(list_links_json)"; then
      exit 1
    fi
    skipped_any=false
    failed_any=false

    for peer in "${target_peers[@]}"; do
      target_url="$(peer_url "$peer")"
      entry="$(find_peer_entry_json "$links_json" "$peer")"
      existing_env_id=""
      if [[ -n "$entry" ]]; then
        {
          IFS= read -r -d '' p_status
          IFS= read -r -d '' env_id
        } < <(
          jq -j '
            def non_empty($fb): if . == null or . == "" then $fb else tostring end;
            [(.status | non_empty("unknown")), (.environmentId | non_empty(""))]
            | map(. + "\u0000") | add
          ' <<<"$entry"
        )
        if [[ "$force" == "false" && ( "$p_status" == "reachable" || "$p_status" == "unreachable" ) ]]; then
          printf 'Peer %s is already linked (%s; use --force to re-link).\n' "$peer" "$p_status"
          continue
        fi
        existing_env_id="$env_id"
      fi

      resolved_code=""
      if [[ "$peer" == "orion" && "$HOST_NAME" != "orion" ]]; then
        resolved_code="$(mint_orion_pairing_code "$target_url")" || true
      fi
      if [[ -z "$resolved_code" ]]; then
        prompt_rc=0
        resolved_code="$(prompt_pairing_code "$peer" "$target_url")" || prompt_rc=$?
        if [[ "$prompt_rc" -eq 10 ]]; then
          skipped_any=true
        elif [[ "$prompt_rc" -ne 0 ]]; then
          failed_any=true
        fi
      fi

      if [[ -n "$resolved_code" ]]; then
        if [[ -n "$existing_env_id" ]]; then
          if ! "$T3_BIN" --log-level warn environment unlink --base-dir "$T3_STATE" "$existing_env_id" >/dev/null; then
            printf 'host-setup-t3-link: warning: failed to unlink previous %s entry (%s); continuing with re-link.\n' "$peer" "$existing_env_id" >&2
          fi
        fi
        if ! link_peer_with_code "$target_url" "$resolved_code"; then
          printf 'host-setup-t3-link: failed to link peer %s.\n' "$peer" >&2
          failed_any=true
        fi
      fi
    done

    printf '\n'
    rc=0
    run_status "${target_peers[@]}" || rc=$?
    if [[ ( "$skipped_any" == "true" || "$failed_any" == "true" ) && "$rc" -eq 0 ]]; then
      exit 1
    fi
    exit "$rc"
    ;;
esac
