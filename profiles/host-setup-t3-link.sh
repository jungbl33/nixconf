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
    --access "$access" >/dev/null 2>&1
}

mode="setup"
strict=false
force=false
ttl=""
label=""
access=""
access_explicit=false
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
      access_explicit=true
      if ! valid_access "$access"; then
        printf 'host-setup-t3-link: invalid --access mode. See --help for valid modes.\n' >&2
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
      printf 'host-setup-t3-link: unknown argument.\n' >&2
      usage >&2
      exit 2
      ;;
    *)
      if ! valid_peer "$1"; then
        printf 'host-setup-t3-link: unknown peer (expected one of: %s)\n' "${fleet_peers[*]}" >&2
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
  printf 'host-setup-t3-link: unknown peer for --unlink (expected one of: %s)\n' "${fleet_peers[*]}" >&2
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
  if ! jq -es '
    length == 1 and (.[0] | type == "array" and all(
      type == "object" and (.urls == null or (.urls | type == "array" and all(type == "string")))
    ))
  ' >/dev/null 2>&1 <<<"$json"; then
    printf 'host-setup-t3-link: t3 environment list returned invalid JSON\n' >&2
    return 1
  fi
  printf '%s\n' "$json"
}

canonical_origin() {
  jq -Rr '
    ascii_downcase
    | capture("^(?<origin>https://[^/?#]+)").origin
    | sub(":443$"; "")
  ' <<<"$1" 2>/dev/null
}

peer_for_origin() {
  local origin="$1" p=""
  for p in "${fleet_peers[@]}"; do
    if [[ "$(peer_url "$p")" == "$origin" ]]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

find_origin_entry_json() {
  local links_json="$1" target_origin="$2" target_label="$3" reject_label_only="${4:-false}"
  jq -c \
    --arg label "$target_label" \
    --arg url "$target_origin" \
    --argjson reject_label_only "$reject_label_only" '
    def origin:
      ascii_downcase
      | capture("^(?<origin>https://[^/?#]+)").origin
      | sub(":443$"; "");
    . as $links
    | [.[] | select((.urls // []) | any(origin == $url))]
    | if length > 1 then error("ambiguous environment links for " + $label)
      elif length == 0 then
        if $reject_label_only and ($links | any(.label == $label))
        then error("label-only match for " + $label + " without its fleet URL")
        else empty end
      else
        .[0] | .environmentId as $id
        | if ($id | type != "string" or length == 0 or test("^-|[\\s\\p{Cc}]"))
          then error("invalid environmentId for " + $label)
          elif ([$links[] | select(.environmentId == $id)] | length) != 1
          then error("ambiguous environmentId for " + $label)
          else . end
      end
  ' <<<"$links_json"
}

find_peer_entry_json() {
  local links_json="$1" peer="$2"
  find_origin_entry_json "$links_json" "$(peer_url "$peer")" "$peer" true
}

listener_active() {
  ss -H -ltn "sport = :$LOCAL_PORT" 2>/dev/null | grep -Fq "127.0.0.1:$LOCAL_PORT"
}

run_status_with_json() {
  local links_json="$1"
  shift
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

  if [[ -z "$links_json" ]]; then
    if ! links_json="$(list_links_json)"; then
      printf '  [UNOBSERVABLE] peer environment link state unavailable\n'
      return 1
    fi
  fi

  local peer="" entry="" p_status="" p_access="" p_expires=""
  for peer in "${check_peers[@]}"; do
    if ! entry="$(find_peer_entry_json "$links_json" "$peer")"; then
      ok=1
      continue
    fi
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
  ssh_out="$(ssh -n -o BatchMode=yes -o ConnectTimeout=5 orion 2>/dev/null \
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
  printf 'host-setup-t3-link: unexpected Orion pairing output (expected "%s <code>")\n' "$target_url" >&2
  return 1
}

prompt_pairing_code() {
  local peer="$1" target_url="$2" pasted="" tok1="" tok2="" extra=""
  printf '\nOn %s, mint a pairing code with:\n  host-setup t3-link --code --label %s\n' "$peer" "$HOST_NAME" >&2
  if [[ ! -t 0 ]]; then
    printf "Non-interactive input; run interactively or pass 'host-setup t3-link --from -'.\n" >&2
    return 10
  fi
  read -r -s -p "Paste code for $peer (or '<url> <code>', Enter to skip): " pasted || true
  printf '\n' >&2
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
    printf "host-setup-t3-link: pasted URL does not match target peer %s (%s).\n" "$peer" "$target_url" >&2
    return 1
  fi
  if [[ "$tok1" == http://* || "$tok1" == https://* ]]; then
    printf 'host-setup-t3-link: pasted URL without pairing code for %s.\n' "$peer" >&2
    return 1
  fi
  printf '%s\n' "$tok1"
  return 0
}

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-t3-link: run as %s without sudo so T3 links stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$mode" == "status" ]]; then
  rc=0
  run_status_with_json "" || rc=$?
  exit "$rc"
fi

case "$mode" in
  code)
    issued_json="$("$T3_BIN" --log-level error auth pairing create \
      --base-dir "$T3_STATE" \
      --ttl "$ttl" \
      --label "$label" \
      --json 2>/dev/null)" || {
      printf 'host-setup-t3-link: pairing code creation failed.\n' >&2
      exit 1
    }
    if ! credential="$(jq -ers 'select(length == 1) | .[0].credential | strings | select(test("^[^\\s\\p{Cc}]+$"))' 2>/dev/null <<<"$issued_json")"; then
      printf 'host-setup-t3-link: invalid pairing credential.\n' >&2
      exit 1
    fi
    printf '%s %s\n' "$self_url" "$credential"
    exit 0
    ;;
  from)
    tmp_from="$(mktemp)"
    trap 'rm -f -- "$tmp_from"' EXIT
    if [[ "$from_path" == "-" ]]; then
      cat >"$tmp_from"
    elif [[ -r "$from_path" ]]; then
      cat -- "$from_path" >"$tmp_from"
    else
      printf 'host-setup-t3-link: cannot read --from file.\n' >&2
      exit 1
    fi

    requested_origins=()
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
      raw_line="${raw_line%$'\r'}"
      tok1=""
      rest=""
      read -r tok1 rest <<<"$raw_line" || true
      if [[ -z "$tok1" || "$tok1" == \#* ]]; then
        continue
      fi
      norm_origin=""
      if ! norm_origin="$(canonical_origin "$tok1")" || [[ -z "$norm_origin" ]]; then
        printf 'host-setup-t3-link: invalid URL in --from input.\n' >&2
        exit 1
      fi
      seen=false
      for existing in "${requested_origins[@]}"; do
        if [[ "$existing" == "$norm_origin" ]]; then
          seen=true
          break
        fi
      done
      if [[ "$seen" == "false" ]]; then
        requested_origins+=("$norm_origin")
      fi
    done <"$tmp_from"

    if [[ ${#requested_origins[@]} -eq 0 ]]; then
      printf 'host-setup-t3-link: no pairing entries found in --from input.\n' >&2
      exit 1
    fi

    "$T3_BIN" --log-level warn environment link \
      --base-dir "$T3_STATE" \
      --access "$access" \
      --from "$tmp_from" >/dev/null 2>&1 || {
      printf 'host-setup-t3-link: batch link failed.\n' >&2
      exit 1
    }

    if ! post_links_json="$(list_links_json)"; then
      exit 1
    fi

    failed_any=false
    for req_origin in "${requested_origins[@]}"; do
      target_peer=""
      target_name="$req_origin"
      if target_peer="$(peer_for_origin "$req_origin")"; then
        target_name="$target_peer"
      fi
      post_entry=""
      if [[ -n "$target_peer" ]]; then
        if ! post_entry="$(find_peer_entry_json "$post_links_json" "$target_peer")"; then
          failed_any=true
          continue
        fi
      else
        if ! post_entry="$(find_origin_entry_json "$post_links_json" "$req_origin" "$target_name")"; then
          failed_any=true
          continue
        fi
      fi
      if [[ -z "$post_entry" ]]; then
        printf 'host-setup-t3-link: peer %s was not linked by batch operation.\n' "$target_name" >&2
        failed_any=true
        continue
      fi
      p_status="$(jq -r '.status // "unknown"' <<<"$post_entry")"
      p_access="$(jq -r '.access // "unknown"' <<<"$post_entry")"
      if [[ "$p_status" != "reachable" && "$p_status" != "unreachable" ]]; then
        printf 'host-setup-t3-link: peer %s link status is %s after batch link.\n' "$target_name" "$p_status" >&2
        failed_any=true
        continue
      fi
      if [[ "$access_explicit" == "true" && "$p_access" != "$access" ]]; then
        if [[ -n "$target_peer" ]]; then
          printf 'host-setup-t3-link: peer %s retained access=%s instead of requested --access %s (use --force --access %s %s to replace).\n' \
            "$target_peer" "$p_access" "$access" "$access" "$target_peer" >&2
        else
          printf 'host-setup-t3-link: %s retained access=%s instead of requested --access %s.\n' \
            "$target_name" "$p_access" "$access" >&2
        fi
        failed_any=true
      fi
    done

    run_status_with_json "$post_links_json" || true
    if [[ "$failed_any" == "true" ]]; then
      exit 1
    fi
    exit 0
    ;;
  unlink)
    if ! links_json="$(list_links_json)"; then
      exit 1
    fi
    entry="$(find_peer_entry_json "$links_json" "$unlink_peer")" || exit 1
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
    linked_peers=()

    for peer in "${target_peers[@]}"; do
      target_url="$(peer_url "$peer")"
      if ! entry="$(find_peer_entry_json "$links_json" "$peer")"; then
        failed_any=true
        continue
      fi
      if [[ -n "$entry" ]]; then
        p_status="$(jq -r '.status // "unknown"' <<<"$entry")"
        p_access="$(jq -r '.access // "unknown"' <<<"$entry")"
        if [[ "$force" == "false" && ( "$p_status" == "reachable" || "$p_status" == "unreachable" ) ]]; then
          if [[ "$access_explicit" == "true" && "$p_access" != "$access" ]]; then
            printf 'host-setup-t3-link: peer %s is already linked with access=%s, not requested --access %s (use --force --access %s to replace).\n' \
              "$peer" "$p_access" "$access" "$access" >&2
            failed_any=true
            continue
          fi
          printf 'Peer %s is already linked (%s, access=%s; use --force to re-link).\n' "$peer" "$p_status" "$p_access"
          continue
        fi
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
        # T3 authenticates a same-origin replacement before changing the saved link.
        if ! link_peer_with_code "$target_url" "$resolved_code"; then
          printf 'host-setup-t3-link: failed to link peer %s.\n' "$peer" >&2
          failed_any=true
        else
          linked_peers+=("$peer")
        fi
      fi
    done

    final_links_json="$links_json"
    if [[ ${#linked_peers[@]} -gt 0 ]]; then
      if ! final_links_json="$(list_links_json)"; then
        exit 1
      fi
      if [[ "$access_explicit" == "true" ]]; then
        for peer in "${linked_peers[@]}"; do
          post_entry=""
          post_access=""
          if ! post_entry="$(find_peer_entry_json "$final_links_json" "$peer")" \
            || [[ -z "$post_entry" ]]; then
            printf 'host-setup-t3-link: failed to verify resulting access for peer %s.\n' "$peer" >&2
            failed_any=true
          else
            post_access="$(jq -r '.access // "unknown"' <<<"$post_entry")"
            if [[ "$post_access" != "$access" ]]; then
              printf 'host-setup-t3-link: peer %s linked with access=%s instead of requested --access %s.\n' \
                "$peer" "$post_access" "$access" >&2
              failed_any=true
            fi
          fi
        done
      fi
    fi

    printf '\n'
    rc=0
    run_status_with_json "$final_links_json" "${target_peers[@]}" || rc=$?
    if [[ ( "$skipped_any" == "true" || "$failed_any" == "true" ) && "$rc" -eq 0 ]]; then
      exit 1
    fi
    exit "$rc"
    ;;
esac
