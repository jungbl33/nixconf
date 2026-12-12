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
  Core:     t3, zen, obsidian
  Optional: vesktop, steam, ritchie, sober (Neumann)
EOF
}

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
data_home="${XDG_DATA_HOME:-$HOME/.local/share}"

app_dirs=()
app_cmd=()
app_pattern=""
app_note=""

load_app_spec() {
  app_dirs=()
  app_cmd=()
  app_pattern=""
  app_note=""
  case "$1" in
    t3)
      app_dirs=("$config_home/t3code-v2")
      app_cmd=(t3code-desktop)
      app_pattern='t3code-desktop|t3code/apps/desktop'
      app_note='Sign in to T3 Connect; keep Local environment OFF when t3code.service runs'
      ;;
    zen)
      app_dirs=("$config_home/zen" "$HOME/.zen")
      app_cmd=(zen)
      app_pattern='(/|\.)zen(-wrapped)?([[:space:]]|$)|/zen-bin'
      app_note='Sign in / sync Zen profile and enable 1Password extension'
      ;;
    obsidian)
      app_dirs=("$config_home/obsidian")
      app_cmd=(obsidian)
      app_pattern='(/|\.)obsidian(-wrapped)?([[:space:]]|$)|/obsidian'
      app_note='Sign in to Obsidian Sync and open SecondBrain'
      ;;
    vesktop)
      app_dirs=("$config_home/vesktop")
      app_cmd=(vesktop)
      app_pattern='(/|\.)vesktop(-wrapped)?([[:space:]]|$)|/vesktop'
      app_note='Sign in to Discord account'
      ;;
    steam)
      app_dirs=("$data_home/Steam")
      app_cmd=(steam)
      app_pattern='(/|\.)steam(-wrapped)?([[:space:]]|$)'
      app_note='Sign in to Steam'
      ;;
    ritchie)
      app_dirs=("$config_home/Moonlight Game Streaming Project" "$data_home/remmina")
      app_cmd=(moonlight)
      app_pattern='(/|\.)moonlight(-wrapped)?([[:space:]]|$)'
      app_note='Pair Moonlight PIN or save Ritchie RDP credentials in Remmina (ritchie-rdp)'
      ;;
    sober)
      app_dirs=("$HOME/.var/app/org.vinegarhq.Sober")
      app_cmd=(flatpak run org.vinegarhq.Sober)
      app_pattern='org\.vinegarhq\.Sober'
      app_note='Launch Sober, keep Automatic Roblox install, and sign in to Roblox'
      ;;
    *)
      return 1
      ;;
  esac
}

app_is_initialized() {
  local dir=""
  load_app_spec "$1" || return 1
  for dir in "${app_dirs[@]}"; do
    if [[ -d "$dir" ]]; then
      return 0
    fi
  done
  return 1
}

app_is_running() {
  local pid="" args=""
  load_app_spec "$1" || return 1
  while read -r pid args; do
    [[ "$pid" == "$$" || "$args" == *host-setup-* ]] && continue
    if [[ "$args" =~ $app_pattern ]]; then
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
      if ! load_app_spec "$1"; then
        printf "host-setup-gui-apps: unknown app '%s'\n" "$1" >&2
        usage >&2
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

core_apps=(t3 zen obsidian)

optional_apps=(vesktop steam ritchie)
if command -v flatpak >/dev/null 2>&1 && flatpak info --user org.vinegarhq.Sober >/dev/null 2>&1; then
  optional_apps+=(sober)
fi

launch_app() {
  local app="$1"
  load_app_spec "$app" || return 1
  if [[ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
    printf '  (no graphical display: run "%s" inside Niri)\n' "${app_cmd[*]}"
    return 0
  fi
  if command -v "${app_cmd[0]}" >/dev/null 2>&1; then
    if ! app_is_running "$app"; then
      nohup "${app_cmd[@]}" </dev/null >/dev/null 2>&1 &
    fi
  else
    printf '  (%s is not on PATH)\n' "${app_cmd[0]}"
  fi
}

print_status_report() {
  local ok=0 app=""
  local -a uninit_core=()

  printf 'Core workstation GUI apps (confirm interactive sign-in inside app):\n'
  for app in "${core_apps[@]}"; do
    load_app_spec "$app"
    if app_is_initialized "$app"; then
      printf '  %-10s [INIT]   profile dir present (%s)\n' "$app" "$app_note"
    else
      printf '  %-10s [UNINIT] not launched yet (%s)\n' "$app" "$app_note"
      uninit_core+=("$app")
      ok=1
    fi
  done

  printf '\nOptional GUI apps:\n'
  for app in "${optional_apps[@]}"; do
    load_app_spec "$app"
    if app_is_initialized "$app"; then
      printf '  %-10s [INIT]     profile dir present (%s)\n' "$app" "$app_note"
    else
      printf '  %-10s [OPTIONAL] not launched yet (%s)\n' "$app" "$app_note"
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
      load_app_spec "$app"
      printf 'Launching %s: %s\n' "$app" "$app_note"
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
    load_app_spec "$app"
    printf '%-10s %s\n' "$app:" "$app_note"
    launch_app "$app"
  done
  exit 0
fi

print_status_report || true
