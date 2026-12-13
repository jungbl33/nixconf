# host-setup: Configure Aven client sync, join via invite, enable sync daemon, or generate a device invite
usage() {
  cat <<'EOF'
Usage: host-setup-aven [--status] [--join] [--invite] [--daemon-only] [--force]

Enroll this workstation as an Aven sync client, join an existing sync group via
invite, enable sync and install its user daemon, or generate a device invite.

Options:
  --status       Check client enrollment, sync.enabled and the background daemon
  --join         Run 'aven sync join' to pair this workstation with an existing device invite
  --invite       Run 'aven sync invite' to pair another laptop or phone
  --daemon-only  Enable sync and install/refresh the background daemon without sync setup
  --force        Retained for compatibility; refuses already-joined clients (use --daemon-only)
  -h, --help     Show this help
EOF
}

mode=""
force=false

set_mode() {
  local next_mode="$1" flag="$2"
  if [[ -n "$mode" && "$mode" != "$next_mode" ]]; then
    printf 'host-setup-aven: %s cannot be combined with --%s\n' "$flag" "$mode" >&2
    usage >&2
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
    --status)
      set_mode "status" "$1"
      shift
      ;;
    --join)
      set_mode "join" "$1"
      shift
      ;;
    --invite)
      set_mode "invite" "$1"
      shift
      ;;
    --daemon-only)
      set_mode "daemon-only" "$1"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    *)
      printf 'host-setup-aven: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

mode="${mode:-setup}"

if [[ "$force" == "true" && "$mode" != "setup" ]]; then
  printf 'host-setup-aven: --force cannot be combined with --%s\n' "$mode" >&2
  usage >&2
  exit 2
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-aven: run as %s without sudo so Aven config and daemon state stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$mode" == "invite" ]]; then
  exec "$AVEN_BIN" sync invite
fi

# Desktop can host the database while a running daemon waits to take over.
# Classify daemon status into healthy, repairable, blocked, or unobservable so
# sync faults, failed probes, or unknown schemas never trigger blind reinstalls.
inspect_daemon_status() {
  local report="" verdict=""
  if ! report="$("$AVEN_BIN" daemon status --json)"; then
    printf 'unobservable\n'
    return 0
  fi
  if verdict="$(jq -ers --arg program "$DAEMON_PROGRAM" '
    if length == 1 and (.[0] | type == "object") then
      .[0]
      | if .version == 1
          and (.installed | type == "boolean")
          and (.loaded | type == "boolean")
          and (.running | type == "boolean")
          and (.executable_matches | type == "null" or type == "boolean")
          and (.paths | type == "object")
          and (.paths.program | type == "null" or type == "string")
          and (.state | type == "string")
        then
          if .installed == false or .loaded == false or .running == false
            or .paths.program != $program or .executable_matches != true
          then "repairable"
          elif .state == "healthy" or .state == "waiting"
          then "healthy"
          elif .state == "blocked" or .state == "degraded"
          then "blocked"
          else "unobservable"
          end
        else "unobservable"
        end
    else "unobservable"
    end
  ' <<<"$report" 2>/dev/null)"; then
    printf '%s\n' "$verdict"
  else
    printf 'unobservable\n'
  fi
}

if [[ "$mode" != "daemon-only" ]]; then
  # Note: upstream `aven sync status` opens the client SQLite DB (creating/migrating it if absent).
  status_json="$("$AVEN_BIN" sync status --json)" || exit 1
  state="$(jq -ersf "$SYNC_JOINED_JQ_FILE" <<<"$status_json")" || exit 1

  if [[ "$mode" == "status" ]]; then
    sync_enabled="$("$AVEN_BIN" config get sync.enabled | tr -d '[:space:]')"
    printf 'sync.enabled: %s\n' "${sync_enabled:-unset}"
    "$AVEN_BIN" sync status
    [[ "$state" == "ready" && "$sync_enabled" == "true" ]] || exit 1
    daemon_state="$(inspect_daemon_status)"
    case "$daemon_state" in
      healthy)
        exit 0
        ;;
      repairable)
        printf 'host-setup-aven: check "aven daemon status" or run --daemon-only to repair the service.\n' >&2
        exit 1
        ;;
      blocked)
        printf 'host-setup-aven: daemon is installed and running, but sync is blocked/degraded. Check "aven daemon status" and "aven sync status".\n' >&2
        exit 1
        ;;
      *)
        printf 'host-setup-aven: cannot observe daemon status from "aven daemon status --json".\n' >&2
        exit 1
        ;;
    esac
  fi

  case "$state" in
    ready)
      if [[ "$force" == "true" ]]; then
        printf 'host-setup-aven: client sync is already configured; upstream "aven sync setup" refuses already-enrolled clients. Check "aven sync status" or run --daemon-only to refresh the daemon.\n' >&2
        exit 1
      else
        sync_enabled="$("$AVEN_BIN" config get sync.enabled | tr -d '[:space:]')"
        daemon_state="$(inspect_daemon_status)"
        case "$daemon_state" in
          unobservable)
            printf 'host-setup-aven: cannot observe daemon status; refusing automatic repair. Check "aven daemon status" or run --daemon-only.\n' >&2
            exit 1
            ;;
          blocked)
            printf 'host-setup-aven: daemon is installed and running, but sync is blocked/degraded; refusing reinstall. Check "aven daemon status" and "aven sync status".\n' >&2
            exit 1
            ;;
          healthy)
            if [[ "$sync_enabled" == "true" ]]; then
              printf 'Aven client sync is already configured and its daemon is running.\n'
              exit 0
            fi
            ;;
        esac
      fi
      ;;
    not-set-up|"$mode"-incomplete)
      "$AVEN_BIN" sync "$mode"
      ;;
    *)
      printf 'host-setup-aven: cannot %s while sync is %s. Check "aven sync status" to resume.\n' "$mode" "$state" >&2
      exit 1
      ;;
  esac
fi

"$AVEN_BIN" config set sync.enabled true
exec "$AVEN_BIN" daemon install --program "$DAEMON_PROGRAM"
