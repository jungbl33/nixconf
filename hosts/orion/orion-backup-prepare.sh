umask 077

staging_dir="${ORION_BACKUP_STAGING_DIR:-$defaultStagingDir}"
# Only the production staging directory is ours to recursively delete.
if [[ "$staging_dir" == "$defaultStagingDir" ]]; then
  rm -rf -- "$defaultStagingDir"
elif [[ -d "$staging_dir" ]]; then
  rmdir -- "$staging_dir"
fi
install -d -m 0700 -- "$staging_dir"

state=/home/jungblee/.local/state
declare -A sources=(
  [t3-statev2.sqlite]="${ORION_BACKUP_T3_DB:-$state/t3code/orion/userdata/statev2.sqlite}"
  [aven-db.sqlite]="${ORION_BACKUP_AVEN_DB:-$state/aven/db.sqlite}"
  [aven-sync-server.sqlite]="${ORION_BACKUP_AVEN_SYNC_DB:-$state/aven/server/sync-server.sqlite}"
  [bot-bus-bot.sqlite]="${ORION_BACKUP_BOT_DB:-$state/bot-bus/bot.sqlite}"
  [bot-bus-bus.sqlite]="${ORION_BACKUP_BUS_DB:-$state/bot-bus/bus.sqlite}"
)

# Reserve the size of all present databases plus 512 MiB on Orion's small root disk.
needed_kib="${ORION_BACKUP_MIN_FREE_KIB:-524288}"
if [[ ! "$needed_kib" =~ ^(0|[1-9][0-9]{0,17})$ ]]; then
  printf 'orion-to-vega backup: invalid ORION_BACKUP_MIN_FREE_KIB: %s\n' "$needed_kib" >&2
  exit 1
fi
for dst in "${!sources[@]}"; do
  src="${sources[$dst]}"
  if [[ ! -f "$src" ]]; then
    if [[ "$dst" == t3-statev2.sqlite ]]; then
      printf 'orion-to-vega backup: required SQLite DB missing: %s\n' "$src" >&2
      exit 1
    fi
    unset 'sources[$dst]'
    continue
  fi
  sources[$dst]="$(realpath -e -- "$src")"
  db_kib="$(du -k -- "${sources[$dst]}" | awk '{print $1}')"
  needed_kib=$((needed_kib + db_kib))
  if [[ -f "${sources[$dst]}-wal" ]]; then
    wal_kib="$(du -k -- "${sources[$dst]}-wal" | awk '{print $1}')"
    needed_kib=$((needed_kib + wal_kib))
  fi
done
avail_kib="$(df -Pk -- "$staging_dir" | awk 'NR==2 {print $4}')"
if (( avail_kib < needed_kib )); then
  printf 'orion-to-vega backup: insufficient free space on %s (avail=%s KiB, needed=%s KiB)\n' "$staging_dir" "$avail_kib" "$needed_kib" >&2
  exit 1
fi

work_dir=""
cleanup_work_dir() {
  if [[ -n "$work_dir" ]]; then
    rm -rf -- "$work_dir"
  fi
}
trap cleanup_work_dir EXIT

# Keep the staging path out of SQLite's dot-command parser, even if it contains quotes.
# Drop to each non-root DB owner's UID/GID when invoked as root so WAL/SHM coordination
# never leaves root-owned 0600 sidecar files in the user's state directories, and avoid
# -readonly because sqlite3 -readonly still creates -shm/-wal on closed WAL DBs without
# cleaning them up on close.
current_uid="$(id -u)"
for dst in "${!sources[@]}"; do
  src="${sources[$dst]}"
  if [[ "$current_uid" -eq 0 ]]; then
    read -r src_uid src_gid < <(stat -c '%u %g' -- "$src")
  else
    src_uid="$current_uid"
    src_gid=""
  fi

  if [[ "$current_uid" -eq 0 && "$src_uid" -ne 0 ]]; then
    work_dir="$(mktemp -d "${staging_dir}.XXXXXX")"
    chown "$src_uid:$src_gid" -- "$work_dir"
    chmod 0700 -- "$work_dir"
    (
      cd -- "$work_dir"
      exec setpriv --reuid="$src_uid" --regid="$src_gid" --clear-groups -- \
        sqlite3 -cmd '.timeout 30000' "$src" ".backup $dst"
    )
    mv -f -- "$work_dir/$dst" "$staging_dir/$dst"
    chown 0:0 -- "$staging_dir/$dst"
    chmod 0600 -- "$staging_dir/$dst"
    rmdir -- "$work_dir"
    work_dir=""
  else
    (
      cd -- "$staging_dir"
      exec sqlite3 -cmd '.timeout 30000' "$src" ".backup $dst"
    )
  fi
done
