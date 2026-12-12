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

app_is_initialized() {
  case "$1" in
    t3) [[ -d "$config_home/t3code-v2" ]] ;;
    zen) [[ -d "$config_home/zen" || -d "$HOME/.zen" ]] ;;
    obsidian) [[ -d "$config_home/obsidian" ]] ;;
    vesktop) [[ -d "$config_home/vesktop" ]] ;;
    steam) [[ -d "$data_home/Steam" ]] ;;
    ritchie) [[ -d "$config_home/Moonlight Game Streaming Project" || -d "$data_home/remmina" ]] ;;
    sober) [[ -d "$HOME/.var/app/org.vinegarhq.Sober" ]] ;;
    *) return 1 ;;
  esac
}

app_note() {
  case "$1" in
    t3) printf 'Sign in to T3 Connect; keep Local environment OFF when t3code.service runs' ;;
    zen) printf 'Sign in / sync Zen profile and enable 1Password extension' ;;
    obsidian) printf 'Sign in to Obsidian Sync and open SecondBrain' ;;
    vesktop) printf 'Sign in to Discord account' ;;
    steam) printf 'Sign in to Steam' ;;
    ritchie) printf 'Pair Moonlight PIN or save Ritchie RDP credentials in Remmina (ritchie-rdp)' ;;
    sober) printf 'Launch Sober, keep Automatic Roblox install, and sign in to Roblox' ;;
    *) return 1 ;;
  esac
}

app_launch_cmd() {
  case "$1" in
    t3) printf 't3code-desktop' ;;
    zen) printf 'zen' ;;
    obsidian) printf 'obsidian' ;;
    vesktop) printf 'vesktop' ;;
    steam) printf 'steam' ;;
    ritchie) printf 'moonlight' ;;
    sober) printf 'flatpak run org.vinegarhq.Sober' ;;
    *) return 1 ;;
  esac
}

app_process_pattern() {
  case "$1" in
    t3) printf 't3code-desktop|t3code/apps/desktop' ;;
    zen) printf '(/|\\.)zen(-wrapped)?([[:space:]]|$)|/zen-bin' ;;
    obsidian) printf '(/|\\.)obsidian(-wrapped)?([[:space:]]|$)|/obsidian' ;;
    vesktop) printf '(/|\\.)vesktop(-wrapped)?([[:space:]]|$)|/vesktop' ;;
    steam) printf '(/|\\.)steam(-wrapped)?([[:space:]]|$)' ;;
    ritchie) printf '(/|\\.)moonlight(-wrapped)?([[:space:]]|$)' ;;
    sober) printf 'org\\.vinegarhq\\.Sober' ;;
    *) return 1 ;;
  esac
}

app_is_running() {
  local pattern="" pid="" args=""
  pattern="$(app_process_pattern "$1")"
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
      if ! app_note "$1" >/dev/null 2>&1; then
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
  local cmd=""
  cmd="$(app_launch_cmd "$app")"
  if [[ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
    printf '  (no graphical display: run "%s" inside Niri)\n' "$cmd"
    return 0
  fi
  if [[ "$app" == "sober" ]]; then
    if command -v flatpak >/dev/null 2>&1; then
      if ! app_is_running "$app"; then
        nohup flatpak run org.vinegarhq.Sober </dev/null >/dev/null 2>&1 &
      fi
    else
      printf '  (flatpak is not on PATH)\n'
    fi
  elif command -v "$cmd" >/dev/null 2>&1; then
    if ! app_is_running "$app"; then
      nohup "$cmd" </dev/null >/dev/null 2>&1 &
    fi
  else
    printf '  (%s is not on PATH)\n' "$cmd"
  fi
}

print_status_report() {
  local ok=0 app=""
  local -a uninit_core=()

  printf 'Core workstation GUI apps (confirm interactive sign-in inside app):\n'
  for app in "${core_apps[@]}"; do
    if app_is_initialized "$app"; then
      printf '  %-10s [INIT]   profile dir present (%s)\n' "$app" "$(app_note "$app")"
    else
      printf '  %-10s [UNINIT] not launched yet (%s)\n' "$app" "$(app_note "$app")"
      uninit_core+=("$app")
      ok=1
    fi
  done

  printf '\nOptional GUI apps:\n'
  for app in "${optional_apps[@]}"; do
    if app_is_initialized "$app"; then
      printf '  %-10s [INIT]     profile dir present (%s)\n' "$app" "$(app_note "$app")"
    else
      printf '  %-10s [OPTIONAL] not launched yet (%s)\n' "$app" "$(app_note "$app")"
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

if [[ "$mode" == "launch" ]]; then
  if [[ "$(id -u)" -eq 0 ]]; then
    printf 'host-setup-gui-apps: run without sudo so GUI profiles stay user-owned.\n' >&2
    exit 1
  fi
  launched_any=false
  for app in "${core_apps[@]}"; do
    if ! app_is_initialized "$app"; then
      printf 'Launching %s: %s\n' "$app" "$(app_note "$app")"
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
  if [[ "$(id -u)" -eq 0 ]]; then
    printf 'host-setup-gui-apps: run without sudo.\n' >&2
    exit 1
  fi
  for app in "${target_apps[@]}"; do
    printf '%-10s %s\n' "$app:" "$(app_note "$app")"
    launch_app "$app"
  done
  exit 0
fi

print_status_report || true
