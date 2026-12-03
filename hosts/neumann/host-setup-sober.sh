# host-setup: Install Sober (Roblox Flatpak) from Flathub on Neumann
flathub_url="https://dl.flathub.org/repo/flathub.flatpakrepo"
app_id="org.vinegarhq.Sober"

usage() {
  cat <<EOF
Usage: host-setup-sober [--status] [--force] [--update]

Configure the user Flathub remote and install $app_id as the current user (no sudo).

Options:
  --status    Check Flathub remote and Sober installation state
  --force     Reinstall $app_id even if already present
  --update    Update user Flatpaks and NVIDIA runtime extensions
  -h, --help  Show this help and post-install notes

After installation:
  flatpak run $app_id   (keep "Automatic" Roblox install on first launch)
EOF
}

mode="install"
force=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --status)
      mode="status"
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    --update)
      mode="update"
      shift
      ;;
    *)
      printf 'host-setup-sober: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-sober: run as jungblee without sudo so --user Flatpak state stays user-owned.\n' >&2
  exit 1
fi

if [[ "$mode" == "status" ]]; then
  if flatpak remotes --user --columns=name 2>/dev/null | grep -qx 'flathub'; then
    printf 'Flathub user remote: configured\n'
  else
    printf 'Flathub user remote: missing\n'
  fi
  if flatpak info --user "$app_id" >/dev/null 2>&1; then
    flatpak info --user "$app_id"
    exit 0
  fi
  printf '%s: not installed\n' "$app_id"
  exit 1
fi

if [[ "$mode" == "update" ]]; then
  exec flatpak update --user
fi

flatpak remote-add --user --if-not-exists flathub "$flathub_url"
if flatpak info --user "$app_id" >/dev/null 2>&1; then
  if [[ "$force" == "false" ]]; then
    printf "%s is already installed for the user. Run 'host-setup-sober --update' to update or --force to reinstall.\n" "$app_id"
    exit 0
  fi
  exec flatpak install --user --reinstall flathub "$app_id"
fi

exec flatpak install --user flathub "$app_id"
