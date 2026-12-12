# host-setup: Inspect and guide remaining workstation GUI app logins
usage() {
  cat <<'EOF'
Usage: host-setup-gui-apps [--status] [--launch] [<app>...]

Inspect profile initialization and show login/preference checklists for
workstation GUI apps whose account state is not declaratively verifiable.

Options:
  --status    Show core & optional GUI app initialization state (exits non-zero if core apps are uninitialized)
  --launch    Launch any uninitialized core GUI apps (requires graphical display) and show checklist
  -h, --help  Show this help and app list

App names:
  Core:     t3, zen, obsidian, fastmail
  Optional: flectar, vesktop, steam, ritchie, sober (Neumann)
EOF
}

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
data_home="${XDG_DATA_HOME:-$HOME/.local/share}"

# Pipe-delimited initialization markers per app (directories or preference files
# created only after the user opens the app interactively).
declare -rA app_markers=(
  [t3]="$config_home/t3code-v2"
  [zen]="$config_home/zen|$HOME/.zen"
  [obsidian]="$config_home/obsidian"
  [fastmail]="$config_home/com.fastmail.Fastmail|$config_home/Fastmail"
  [flectar]="$data_home/flectar-mail|$config_home/flectar-mail"
  [vesktop]="$config_home/vesktop/state.json"
  [steam]="$data_home/Steam"
  [ritchie]="$config_home/Moonlight Game Streaming Project|$config_home/remmina/remmina.pref"
  [sober]="$HOME/.var/app/org.vinegarhq.Sober"
)

declare -rA app_cmd=(
  [t3]='t3code-desktop'
  [zen]='zen'
  [obsidian]='obsidian'
  [fastmail]='fastmail'
  [flectar]='flectar-mail'
  [vesktop]='vesktop'
  [steam]='steam'
  [ritchie]='moonlight'
  [sober]='flatpak run org.vinegarhq.Sober'
)

declare -rA app_pattern=(
  [t3]='t3code-desktop|t3code/apps/desktop'
  [zen]='(/|\.)zen(-wrapped)?([[:space:]]|$)|/zen-bin'
  [obsidian]='(/|\.)obsidian(-wrapped)?([[:space:]]|$)|/obsidian'
  [fastmail]='(/|\.)fastmail(-desktop)?(-wrapped)?([[:space:]]|$)|/fastmail'
  [flectar]='(/|\.)flectar-mail(-wrapped)?([[:space:]]|$)'
  [vesktop]='(/|\.)vesktop(-wrapped)?([[:space:]]|$)|/vesktop'
  [steam]='(/|\.)steam(-wrapped)?([[:space:]]|$)'
  [ritchie]='(/|\.)moonlight(-wrapped)?([[:space:]]|$)'
  [sober]='org\.vinegarhq\.Sober'
)

declare -rA app_note=(
  [t3]='Sign in to T3 Connect; keep Local environment OFF when t3code.service runs'
  [zen]='Sign in / sync Zen profile and enable 1Password extension'
  [obsidian]='Sign in to Obsidian Sync'
  [fastmail]='Sign in to Fastmail Desktop and disable in-app notifications (Noctalia owns alerts)'
  [flectar]='Optional JMAP GUI; keep notifications off'
  [vesktop]='Sign in to Discord account'
  [steam]='Sign in to Steam'
  [ritchie]='Pair Moonlight PIN or save Ritchie RDP credentials in Remmina (ritchie-rdp)'
  [sober]='Launch Sober, keep Automatic Roblox install, and sign in to Roblox'
)

app_exists() {
  [[ "$1" =~ ^[a-z0-9]+$ && -n "${app_note[$1]+x}" ]]
}

app_is_initialized() {
  local app="$1" marker=""
  local -a markers=()
  IFS='|' read -r -a markers <<<"${app_markers[$app]}"
  for marker in "${markers[@]}"; do
    if [[ -e "$marker" ]]; then
      return 0
    fi
  done
  return 1
}

app_is_running() {
  local app="$1" pid="" args=""
  local pattern="${app_pattern[$app]}"
  while read -r pid args; do
    [[ "$pid" == "$$" || "$args" == *host-setup-* ]] && continue
    if [[ "$args" =~ $pattern ]]; then
      return 0
    fi
  done < <(ps -u "$(id -u)" -o pid=,args= 2>/dev/null || true)
  return 1
}

mode="guide"
target_apps=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --status)
      if [[ "$mode" == "launch" ]]; then
        printf 'host-setup-gui-apps: --status and --launch cannot be combined\n' >&2
        exit 2
      fi
      mode="status"
      shift
      ;;
    --launch)
      if [[ "$mode" == "status" ]]; then
        printf 'host-setup-gui-apps: --status and --launch cannot be combined\n' >&2
        exit 2
      fi
      mode="launch"
      shift
      ;;
    -*)
      printf 'host-setup-gui-apps: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if ! app_exists "$1"; then
        printf "host-setup-gui-apps: unknown app '%s'\n" "$1" >&2
        usage >&2
        exit 2
      fi
      if [[ "$1" == "sober" && "${HOST_NAME:-}" != "neumann" ]]; then
        printf "host-setup-gui-apps: app 'sober' is only available on neumann (this host is %s)\n" "${HOST_NAME:-unknown}" >&2
        exit 2
      fi
      target_apps+=("$1")
      shift
      ;;
  esac
done

if [[ "$mode" != "guide" && ${#target_apps[@]} -gt 0 ]]; then
  printf 'host-setup-gui-apps: app names cannot be combined with --status or --launch\n' >&2
  exit 2
fi

core_apps=(t3 zen obsidian fastmail)

optional_apps=(flectar vesktop steam ritchie)
if [[ "${HOST_NAME:-}" == "neumann" ]] \
  && command -v flatpak >/dev/null 2>&1 \
  && flatpak info --user org.vinegarhq.Sober >/dev/null 2>&1; then
  optional_apps+=(sober)
fi

launch_app() {
  local app="$1"
  local -a cmd=()
  read -r -a cmd <<<"${app_cmd[$app]}"
  if [[ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
    printf '  (no graphical display: run "%s" inside Niri)\n' "${cmd[*]}"
    return 0
  fi
  if command -v "${cmd[0]}" >/dev/null 2>&1; then
    if ! app_is_running "$app"; then
      nohup "${cmd[@]}" </dev/null >/dev/null 2>&1 &
    fi
  else
    printf '  (%s is not on PATH)\n' "${cmd[0]}"
  fi
}

print_status_report() {
  local ok=0 app=""
  local -a uninit_core=()

  printf 'Core workstation GUI apps (confirm interactive sign-in inside app):\n'
  for app in "${core_apps[@]}"; do
    if app_is_initialized "$app"; then
      printf '  %-10s [INIT]   profile state present (%s)\n' "$app" "${app_note[$app]}"
    else
      printf '  %-10s [UNINIT] not launched yet (%s)\n' "$app" "${app_note[$app]}"
      uninit_core+=("$app")
      ok=1
    fi
  done

  printf '\nOptional GUI apps:\n'
  for app in "${optional_apps[@]}"; do
    if app_is_initialized "$app"; then
      printf '  %-10s [INIT]     profile state present (%s)\n' "$app" "${app_note[$app]}"
    else
      printf '  %-10s [OPTIONAL] not launched yet (%s)\n' "$app" "${app_note[$app]}"
    fi
  done

  if [[ ${#uninit_core[@]} -gt 0 ]]; then
    printf "\nNext: run 'host-setup gui-apps --launch' (or 'host-setup gui-apps <app>') to open & sign in.\n"
  fi
  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  rc=0
  print_status_report || rc=$?
  exit "$rc"
fi

if [[ "$mode" == "launch" || ${#target_apps[@]} -gt 0 ]]; then
  if [[ "$(id -u)" -eq 0 ]]; then
    printf 'host-setup-gui-apps: run without sudo so GUI profiles stay user-owned.\n' >&2
    exit 1
  fi
fi

if [[ "$mode" == "launch" ]]; then
  launched_any=false
  for app in "${core_apps[@]}"; do
    if ! app_is_initialized "$app"; then
      printf 'Launching %s: %s\n' "$app" "${app_note[$app]}"
      launch_app "$app"
      launched_any=true
    fi
  done
  if [[ "$launched_any" == "false" ]]; then
    printf 'All core workstation GUI apps already have initialized profile directories.\n'
  fi
  printf '\n'
  print_status_report || true
  exit 0
fi

if [[ ${#target_apps[@]} -gt 0 ]]; then
  for app in "${target_apps[@]}"; do
    printf '%-10s %s\n' "$app:" "${app_note[$app]}"
    launch_app "$app"
  done
  exit 0
fi

print_status_report || true
