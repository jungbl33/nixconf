# host-setup: Link and verify T3 Code peer environments across the fleet
usage() {
  cat <<EOF
Usage: host-setup-t3-link [--status [--strict]] [--force] [--access <mode>] [peer...]
       host-setup-t3-link --code [--ttl <duration>] [--label <label>]
       host-setup-t3-link --from <file|-> [--access <mode>]
       host-setup-t3-link --unlink <peer>

Link this host ($HOST_NAME, $SELF_URL) with its fleet peers:
  $PEERS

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
  for p in $PEERS; do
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

mode="setup"
strict=false
force=false
ttl="15m"
label="t3-link"
access="full-access"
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
      if [[ "$mode" != "setup" && "$mode" != "status" ]]; then
        printf 'host-setup-t3-link: --status cannot be combined with other actions\n' >&2
        exit 2
      fi
      mode="status"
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
      if [[ "$mode" != "setup" && "$mode" != "code" ]]; then
        printf 'host-setup-t3-link: --code cannot be combined with other actions\n' >&2
        exit 2
      fi
      mode="code"
      shift
      ;;
    --ttl)
      if [[ $# -lt 2 ]]; then
        printf 'host-setup-t3-link: missing value for --ttl\n' >&2
        exit 2
      fi
      ttl="$2"
      shift 2
      ;;
    --label)
      if [[ $# -lt 2 ]]; then
        printf 'host-setup-t3-link: missing value for --label\n' >&2
        exit 2
      fi
      label="$2"
      shift 2
      ;;
    --access)
      if [[ $# -lt 2 ]]; then
        printf 'host-setup-t3-link: missing value for --access\n' >&2
        exit 2
      fi
      access="$2"
      if ! valid_access "$access"; then
        printf 'host-setup-t3-link: invalid --access mode: %s\n' "$access" >&2
        exit 2
      fi
      shift 2
      ;;
    --from)
      if [[ $# -lt 2 ]]; then
        printf 'host-setup-t3-link: missing value for --from\n' >&2
        exit 2
      fi
      if [[ "$mode" != "setup" && "$mode" != "from" ]]; then
        printf 'host-setup-t3-link: --from cannot be combined with other actions\n' >&2
        exit 2
      fi
      mode="from"
      from_path="$2"
      shift 2
      ;;
    --unlink)
      if [[ $# -lt 2 ]]; then
        printf 'host-setup-t3-link: missing value for --unlink\n' >&2
        exit 2
      fi
      if [[ "$mode" != "setup" && "$mode" != "unlink" ]]; then
        printf 'host-setup-t3-link: --unlink cannot be combined with other actions\n' >&2
        exit 2
      fi
      mode="unlink"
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
        printf "host-setup-t3-link: unknown peer '%s' (expected one of: %s)\n" "$1" "$PEERS" >&2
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
if [[ "$mode" != "setup" && ${#target_peers[@]} -gt 0 ]]; then
  printf 'host-setup-t3-link: positional peers can only be used in default link mode\n' >&2
  exit 2
fi
if [[ "$mode" == "unlink" ]] && ! valid_peer "$unlink_peer"; then
  printf "host-setup-t3-link: unknown peer '%s' for --unlink (expected one of: %s)\n" "$unlink_peer" "$PEERS" >&2
  exit 2
fi

list_links_json() {
  local json=""
  if json="$("$T3_BIN" --log-level error environment list --base-dir "$T3_STATE" --json 2>/dev/null || true)" \
    && [[ -n "$json" ]] \
    && jq -e 'type == "array"' >/dev/null 2>&1 <<<"$json"; then
    printf '%s\n' "$json"
  else
    printf '[]\n'
  fi
}

find_peer_entry_json() {
  local links_json="$1"
  local peer="$2"
  local peer_url="https://t3.${peer}.tailscale.jungbl33.com"
  jq -c --arg peer "$peer" --arg url "$peer_url" '
    first(.[] | select((.label == $peer) or ((.urls // []) | any(. == $url or startswith($url + "/"))))) // empty
  ' <<<"$links_json"
}

listener_active() {
  ss -H -ltn "sport = :$LOCAL_PORT" 2>/dev/null | grep -Fq "127.0.0.1:$LOCAL_PORT"
}

run_status() {
  local ok=0
  local svc_state="unknown"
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

  printf 'Local T3 server (%s): %s (127.0.0.1:%s)\n' "$HOST_NAME" "$SELF_URL" "$LOCAL_PORT"
  printf '  t3code.service:    %s\n' "$svc_state"
  printf '  loopback port:     %s\n' "$listen_state"
  printf 'Peer environment links:\n'

  local links_json=""
  links_json="$(list_links_json)"
  local peer="" entry="" p_status="" p_access="" p_expires=""
  for peer in $PEERS; do
    entry="$(find_peer_entry_json "$links_json" "$peer")"
    if [[ -z "$entry" ]]; then
      printf '  %-10s [NOT LINKED] https://t3.%s.tailscale.jungbl33.com\n' "$peer" "$peer"
      ok=1
    else
      p_status="$(jq -r '.status // "unknown"' <<<"$entry")"
      p_access="$(jq -r '.access // "unknown"' <<<"$entry")"
      p_expires="$(jq -r '.expiresAt // "-"' <<<"$entry")"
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
          printf '  %-10s [LINKED (%s)] access=%s expires=%s\n' "$peer" "$p_status" "$p_access" "$p_expires"
          ;;
      esac
    fi
  done

  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  run_status
  exit $?
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-t3-link: run as %s without sudo so T3 links stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$mode" == "code" ]]; then
  issued_json="$("$T3_BIN" --log-level error auth pairing create \
    --base-dir "$T3_STATE" \
    --ttl "$ttl" \
    --label "$label" \
    --json)"
  credential="$(jq -er '.credential' <<<"$issued_json")"
  printf '%s %s\n' "$SELF_URL" "$credential"
  exit 0
fi

if [[ "$mode" == "from" ]]; then
  "$T3_BIN" --log-level warn environment link \
    --base-dir "$T3_STATE" \
    --access "$access" \
    --from "$from_path"
  run_status || true
  exit 0
fi

if [[ "$mode" == "unlink" ]]; then
  links_json="$(list_links_json)"
  entry="$(find_peer_entry_json "$links_json" "$unlink_peer")"
  if [[ -z "$entry" ]]; then
    printf "Peer '%s' is not currently linked.\n" "$unlink_peer"
    exit 0
  fi
  env_id="$(jq -er '.environmentId' <<<"$entry")"
  exec "$T3_BIN" --log-level warn environment unlink --base-dir "$T3_STATE" "$env_id"
fi

if ! listener_active; then
  printf 'host-setup-t3-link: local T3 backend is not listening on 127.0.0.1:%s.\n' "$LOCAL_PORT" >&2
  printf "Check 'systemctl --user status t3code.service' first.\n" >&2
  exit 1
fi

if [[ ${#target_peers[@]} -eq 0 ]]; then
  for peer in $PEERS; do
    target_peers+=("$peer")
  done
fi

links_json="$(list_links_json)"
skipped_any=false

for peer in "${target_peers[@]}"; do
  peer_url="https://t3.${peer}.tailscale.jungbl33.com"
  entry="$(find_peer_entry_json "$links_json" "$peer")"
  if [[ -n "$entry" ]]; then
    p_status="$(jq -r '.status // "unknown"' <<<"$entry")"
    env_id="$(jq -r '.environmentId // ""' <<<"$entry")"
    if [[ "$force" == "false" && "$p_status" != "expired" ]]; then
      printf 'Peer %s is already linked (%s; use --force to re-link).\n' "$peer" "$p_status"
      continue
    fi
    if [[ -n "$env_id" ]]; then
      "$T3_BIN" --log-level warn environment unlink --base-dir "$T3_STATE" "$env_id" >/dev/null 2>&1 || true
    fi
  fi

  linked_peer=false
  if [[ "$peer" == "orion" && "$HOST_NAME" != "orion" ]]; then
    printf 'Attempting automatic pairing code mint on Orion over SSH...\n'
    ssh_out=""
    if ssh_out="$(ssh -o BatchMode=yes -o ConnectTimeout=5 orion \
      "PATH=\"/etc/profiles/per-user/${USER_NAME}/bin:\$PATH\" host-setup-t3-link --code --label '${HOST_NAME}'" 2>/dev/null)"; then
      auto_code="${ssh_out##*[[:space:]]}"
      if [[ -n "$auto_code" ]]; then
        "$T3_BIN" --log-level warn environment link \
          --base-dir "$T3_STATE" \
          "$peer_url" \
          --pairing-code "$auto_code" \
          --access "$access"
        linked_peer=true
      fi
    fi
  fi

  if [[ "$linked_peer" == "false" ]]; then
    printf '\nOn %s, mint a pairing code with:\n  host-setup t3-link --code --label %s\n' "$peer" "$HOST_NAME"
    if [[ -t 0 ]]; then
      pasted=""
      read -r -p "Paste code for $peer (or '<url> <code>', Enter to skip): " pasted || true
      pasted="${pasted%$'\r'}"
      pasted="${pasted#"${pasted%%[![:space:]]*}"}"
      pasted="${pasted%"${pasted##*[![:space:]]}"}"
      if [[ -n "$pasted" ]]; then
        code="${pasted##*[[:space:]]}"
        "$T3_BIN" --log-level warn environment link \
          --base-dir "$T3_STATE" \
          "$peer_url" \
          --pairing-code "$code" \
          --access "$access"
      else
        printf 'Skipped %s.\n' "$peer"
        skipped_any=true
      fi
    else
      printf "Non-interactive input; run interactively or pass 'host-setup t3-link --from -'.\n"
      skipped_any=true
    fi
  fi
done

printf '\n'
run_status
rc=$?
if [[ "$skipped_any" == "true" && "$rc" -eq 0 ]]; then
  exit 1
fi
exit "$rc"
