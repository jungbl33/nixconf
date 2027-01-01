set -euo pipefail

mode="${1:-}"
case "$mode" in
  --boot|--prepare|--cleanup) ;;
  *)
    printf 'Usage: guest-home-reset <--boot|--prepare|--cleanup>\n' >&2
    exit 2
    ;;
esac

GUEST_USER="${GUEST_USER:-guest}"
GUEST_UID="${GUEST_UID:-1999}"
GUEST_GID="${GUEST_GID:-1999}"
GUEST_HOME="${GUEST_HOME:-/home/guest}"
HJEM_STATE_DIR="${HJEM_STATE_DIR:-/var/lib/hjem}"
SCRATCH_DIRS="${SCRATCH_DIRS:-/tmp /var/tmp /dev/shm}"
NM_CONN_DIRS="${NM_CONN_DIRS:-/etc/NetworkManager/system-connections /run/NetworkManager/system-connections}"
LINGER_DIR="${LINGER_DIR:-/var/lib/systemd/linger}"
ACCOUNTS_DIR="${ACCOUNTS_DIR:-/var/lib/AccountsService}"
COREDUMP_DIR="${COREDUMP_DIR:-/var/lib/systemd/coredump}"
JOURNAL_DIR="${JOURNAL_DIR:-/var/log/journal}"
LOCK_FILE="${LOCK_FILE:-/run/lock/guest-home-reset.lock}"

mkdir -p "$(dirname "$LOCK_FILE")"
exec 9>"$LOCK_FILE"
flock 9

has_non_manager_session() {
  command -v loginctl >/dev/null 2>&1 || return 1
  local sid _uid user _rest state sclass
  while read -r sid _uid user _rest; do
    [ "$user" = "$GUEST_USER" ] || continue
    sclass="$(loginctl show-session -p Class --value "$sid" 2>/dev/null || true)"
    case "$sclass" in
      manager|manager-early) continue ;;
    esac
    state="$(loginctl show-session -p State --value "$sid" 2>/dev/null || true)"
    if [ "$state" = "active" ] || [ "$state" = "online" ]; then
      return 0
    fi
  done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
  return 1
}

if [ "$mode" = "--cleanup" ]; then
  if command -v systemctl >/dev/null 2>&1; then
    sys_state="$(systemctl is-system-running 2>/dev/null || true)"
    if [ "$sys_state" = "stopping" ]; then
      exit 0
    fi
  fi
  # Give pam_systemd a short window to finish closing the exiting user session.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    has_non_manager_session || break
    sleep 0.2
  done
  if has_non_manager_session; then
    exit 0
  fi
elif [ "$mode" = "--prepare" ]; then
  if has_non_manager_session; then
    printf 'guest-home-reset: refusing login prepare while another %s session is active\n' "$GUEST_USER" >&2
    exit 1
  fi
elif [ "$mode" = "--boot" ]; then
  if has_non_manager_session; then
    printf 'guest-home-reset: refusing boot reset while a %s session is active\n' "$GUEST_USER" >&2
    exit 1
  fi
fi

rc=0

if [ "$mode" = "--prepare" ] || [ "$mode" = "--cleanup" ]; then
  # Clear any linger flag guest may have enabled before terminating the user slice.
  if command -v loginctl >/dev/null 2>&1; then
    loginctl disable-linger "$GUEST_USER" 2>/dev/null || true
    loginctl terminate-user "$GUEST_USER" 2>/dev/null || true
  fi
  rm -f "$LINGER_DIR/$GUEST_USER" || rc=1

  if command -v pkill >/dev/null 2>&1; then
    for _ in 1 2 3 4 5 6 7 8; do
      pgrep -u "$GUEST_UID" >/dev/null 2>&1 || break
      sleep 0.25
    done
    pkill -KILL -u "$GUEST_UID" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -u "$GUEST_UID" >/dev/null 2>&1 || break
      sleep 0.2
    done
    if pgrep -u "$GUEST_UID" >/dev/null 2>&1; then
      printf 'guest-home-reset: lingering processes remain for uid %s\n' "$GUEST_UID" >&2
      rc=1
    fi
  fi
else
  rm -f "$LINGER_DIR/$GUEST_USER" || rc=1
fi

# Reset AccountsService state, coredumps, and UID-scoped user journal files.
rm -f "$ACCOUNTS_DIR/users/$GUEST_USER" "$ACCOUNTS_DIR/icons/$GUEST_USER" || rc=1

if [ -d "$COREDUMP_DIR" ] && [ ! -L "$COREDUMP_DIR" ]; then
  find "$COREDUMP_DIR" -ignore_readdir_race -maxdepth 1 -type f -name "core.*.${GUEST_UID}.*" -delete || rc=1
fi

if [ -d "$JOURNAL_DIR" ] && [ ! -L "$JOURNAL_DIR" ]; then
  if [ "$mode" != "--boot" ] && command -v journalctl >/dev/null 2>&1 \
     && [ -n "$(find "$JOURNAL_DIR" -ignore_readdir_race -maxdepth 2 -type f -name "user-${GUEST_UID}.journal" 2>/dev/null || true)" ]; then
    journalctl --rotate >/dev/null 2>&1 || true
  fi
  find "$JOURNAL_DIR" -ignore_readdir_race -maxdepth 2 -type f \
    \( -name "user-${GUEST_UID}.journal" -o -name "user-${GUEST_UID}@*.journal" \) \
    -delete || rc=1
fi

# Unmount any FUSE or nested mounts inside /home/guest deepest-first before
# removing files so a leftover user mount cannot abort or bypass the wipe.
# `findmnt -rn` escapes spaces and special bytes as `\xHH`; decode via printf %b.
if [ -L "$GUEST_HOME" ]; then
  printf 'guest-home-reset: refusing symlinked home directory %s\n' "$GUEST_HOME" >&2
  rc=1
else
  if [ -d "$GUEST_HOME" ] && command -v findmnt >/dev/null 2>&1 && command -v umount >/dev/null 2>&1; then
    while IFS= read -r target_raw; do
      [ -n "$target_raw" ] || continue
      printf -v target '%b' "$target_raw"
      [ "$target" != "$GUEST_HOME" ] || continue
      umount -- "$target" 2>/dev/null || umount -l -- "$target" 2>/dev/null || rc=1
    done < <(findmnt -rn -o TARGET -R "$GUEST_HOME" 2>/dev/null | awk '{ print length, $0 }' | sort -rn | cut -d' ' -f2- || true)
  fi

  if ! install -d -m 0700 -o "$GUEST_UID" -g "$GUEST_GID" "$GUEST_HOME"; then
    rc=1
  else
    find "$GUEST_HOME" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + || rc=1
    if [ -n "$(find "$GUEST_HOME" -mindepth 1 -maxdepth 1 2>/dev/null || true)" ]; then
      printf 'guest-home-reset: failed to empty %s\n' "$GUEST_HOME" >&2
      rc=1
    fi
    chown "$GUEST_UID:$GUEST_GID" "$GUEST_HOME" || rc=1
    chmod 0700 "$GUEST_HOME" || rc=1
  fi
fi

# Shared scratch may contain inaccessible FUSE mounts belonging to other users.
GUEST_UID="$GUEST_UID" GUEST_GID="$GUEST_GID" SCRATCH_DIRS="$SCRATCH_DIRS" \
  python3 -I "$GUEST_SCRATCH_WIPE" || rc=1

# Delete ALL NetworkManager profiles (Wi-Fi, VPN, Ethernet, etc.) scoped to
# user:guest via live nmcli (when NetworkManager is running) AND remove any
# matching .nmconnection files on disk/run (covers boot before NM starts and
# hard power-off after direct `nmcli connection add save yes`).
if command -v nmcli >/dev/null 2>&1; then
  while IFS= read -r uuid; do
    [ -n "$uuid" ] || continue
    perms="$(nmcli -e no -g connection.permissions connection show uuid "$uuid" 2>/dev/null || true)"
    perms_compact="${perms//[[:space:]]/}"
    case ",${perms_compact}," in
      *",user:${GUEST_USER},"*)
        nmcli connection delete uuid "$uuid" >/dev/null 2>&1 || rc=1
        ;;
    esac
  done < <(nmcli -t -f UUID connection show 2>/dev/null || true)
fi

for nmdir in $NM_CONN_DIRS; do
  if [ -d "$nmdir" ] && [ ! -L "$nmdir" ]; then
    for conn_file in "$nmdir"/*; do
      [ -f "$conn_file" ] && [ ! -L "$conn_file" ] || continue
      if grep -Eq "^permissions=([^;]*;)*user:${GUEST_USER}(:[^;]*)?(;|\$)" "$conn_file" 2>/dev/null; then
        rm -f -- "$conn_file" || rc=1
      fi
    done
  fi
done

rm -f "$HJEM_STATE_DIR/manifest-${GUEST_USER}.json" "$HJEM_STATE_DIR/actions-${GUEST_USER}.json" || rc=1
rm -rf "$HJEM_STATE_DIR/gc-roots-${GUEST_USER}" || rc=1

# On synchronous login prepare, re-apply guest's declarative Hjem files before
# pam_systemd starts user@1999.service and Niri launches. Fail closed on error.
if [ "$mode" = "--prepare" ]; then
  if [ "$rc" -ne 0 ]; then
    exit "$rc"
  fi
  if command -v systemctl >/dev/null 2>&1; then
    timeout 20 systemctl restart \
      "hjem-activate@${GUEST_USER}.service" \
      "hjem-update-state@${GUEST_USER}.service" || exit 1
  fi
fi

exit "$rc"
