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

is_finger_enrolled() {
  local listed="$1" target="$2" line=""
  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*-[[:space:]]+(#[0-9]+:[[:space:]]+)?(.+)$ && "${BASH_REMATCH[2]}" == "$target" ]]; then
      return 0
    fi
  done <<< "$listed"
  return 1
}

has_any_enrolled_finger() {
  local listed="$1" line=""
  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*-[[:space:]]+(#[0-9]+:[[:space:]]+)?(.+)$ && "${BASH_REMATCH[2]}" != "None" ]]; then
      return 0
    fi
  done <<< "$listed"
  return 1
}

mode="enroll"
force=false
finger="$default_finger"
finger_explicit=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --list)
      mode="list"
      shift
      ;;
    --status)
      mode="status"
      shift
      ;;
    --verify)
      mode="verify"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    -f|--finger)
      if [[ $# -lt 2 ]]; then
        printf 'host-setup-fingerprint: missing value for %s\n' "$1" >&2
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

case "$mode" in
  list)
    fprintd-list "$USER_NAME"
    ;;
  status)
    enrolled="$(fprintd-list "$USER_NAME" 2>/dev/null || true)"
    if [[ -n "$enrolled" ]]; then
      printf '%s\n' "$enrolled"
    else
      fprintd-list "$USER_NAME"
    fi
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
    enrolled="$(fprintd-list "$USER_NAME" 2>/dev/null || true)"
    if [[ "$force" == "false" ]] && is_finger_enrolled "$enrolled" "$finger"; then
      printf "Finger '%s' is already enrolled for %s:\n%s\n" "$finger" "$USER_NAME" "$enrolled"
      printf 'Use --force to re-enroll or --verify to test.\n'
      exit 0
    fi
    fprintd-enroll -f "$finger" "$USER_NAME"
    fprintd-list "$USER_NAME"
    printf "Run 'host-setup-fingerprint --verify -f %s' to confirm.\n" "$finger"
    ;;
esac
