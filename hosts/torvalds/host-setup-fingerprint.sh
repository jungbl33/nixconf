# host-setup: Enroll fingerprint on Torvalds and verify reader state
default_finger="right-index-finger"

usage() {
  cat <<EOF
Usage: host-setup-fingerprint [--list|--status] [--verify] [--force] [-f|--finger <name>]

Enroll and verify biometric prints for '$USER_NAME' on Torvalds
(used only by Noctalia lockscreen and polkit-1).

Options:
  --list                List enrolled fingers for $USER_NAME
  --status              Show enrolled fingers and exit non-zero if none (or -f slot) is enrolled
  --verify              Verify an already-enrolled finger
  --force               Re-enroll even if the selected finger is already listed
  -f, --finger <name>   Finger slot (default: $default_finger)
  -h, --help            Show this help and firmware update notes

First-time reader firmware steps (reboot/power-off may be required):
  lsusb | grep 06cb:00bd
  fwupdmgr get-devices && sudo fwupdmgr refresh && sudo fwupdmgr get-updates && sudo fwupdmgr update
EOF
}

valid_finger() {
  case "$1" in
    left-thumb|left-index-finger|left-middle-finger|left-ring-finger|left-little-finger|\
    right-thumb|right-index-finger|right-middle-finger|right-ring-finger|right-little-finger)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

list_enrolled_fingers() {
  local listed="$1" line="" candidate=""
  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*-[[:space:]]+(#[0-9]+:[[:space:]]+)?([A-Za-z-]+)[[:space:]]*$ ]]; then
      candidate="${BASH_REMATCH[2],,}"
      if valid_finger "$candidate"; then
        printf '%s\n' "$candidate"
      fi
    fi
  done <<< "$listed"
}

is_finger_enrolled() {
  local listed="$1" target="$2" slot=""
  while IFS= read -r slot; do
    if [[ "$slot" == "$target" ]]; then
      return 0
    fi
  done < <(list_enrolled_fingers "$listed")
  return 1
}

has_any_enrolled_finger() {
  local listed="$1" slot=""
  while IFS= read -r slot; do
    if [[ -n "$slot" ]]; then
      return 0
    fi
  done < <(list_enrolled_fingers "$listed")
  return 1
}

mode="enroll"
force=false
finger="$default_finger"
finger_explicit=false

set_mode() {
  local next_mode="$1" flag="$2"
  if [[ "$mode" != "enroll" && "$mode" != "$next_mode" ]]; then
    printf 'host-setup-fingerprint: %s cannot be combined with other actions\n' "$flag" >&2
    exit 2
  fi
  mode="$next_mode"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --list)
      set_mode "list" "--list"
      shift
      ;;
    --status)
      set_mode "status" "--status"
      shift
      ;;
    --verify)
      set_mode "verify" "--verify"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    -f|--finger)
      if [[ $# -lt 2 || -z "$2" ]] || ! valid_finger "$2"; then
        printf 'host-setup-fingerprint: invalid finger name for %s: %s\n' "$1" "${2:-<empty>}" >&2
        exit 2
      fi
      finger="$2"
      finger_explicit=true
      shift 2
      ;;
    *)
      printf 'host-setup-fingerprint: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$force" == "true" && "$mode" != "enroll" ]]; then
  printf 'host-setup-fingerprint: --force is only valid for fingerprint enrollment\n' >&2
  exit 2
fi
if [[ "$finger_explicit" == "true" && "$mode" == "list" ]]; then
  printf 'host-setup-fingerprint: -f/--finger cannot be combined with --list\n' >&2
  exit 2
fi

case "$mode" in
  list)
    fprintd-list "$USER_NAME"
    ;;
  status)
    enrolled="$(fprintd-list "$USER_NAME")"
    printf '%s\n' "$enrolled"
    if [[ "$finger_explicit" == "true" ]]; then
      if is_finger_enrolled "$enrolled" "$finger"; then
        exit 0
      fi
      exit 1
    fi
    if has_any_enrolled_finger "$enrolled"; then
      exit 0
    fi
    exit 1
    ;;
  verify)
    exec fprintd-verify -f "$finger" "$USER_NAME"
    ;;
  enroll)
    if [[ "$force" == "false" ]]; then
      if ! enrolled="$(fprintd-list "$USER_NAME")"; then
        printf 'host-setup-fingerprint: cannot inspect enrolled fingers. Use --force to enroll anyway.\n' >&2
        exit 1
      fi
      if is_finger_enrolled "$enrolled" "$finger"; then
        printf "Finger '%s' is already enrolled for %s:\n%s\n" "$finger" "$USER_NAME" "$enrolled"
        printf 'Use --force to re-enroll or --verify to test.\n'
        exit 0
      fi
    fi
    fprintd-enroll -f "$finger" "$USER_NAME"
    enrolled="$(fprintd-list "$USER_NAME")"
    printf '%s\n' "$enrolled"
    if ! is_finger_enrolled "$enrolled" "$finger"; then
      printf "host-setup-fingerprint: enrollment did not confirm slot '%s' for %s.\n" "$finger" "$USER_NAME" >&2
      exit 1
    fi
    printf "Run 'host-setup-fingerprint --verify -f %s' to confirm.\n" "$finger"
    ;;
esac
