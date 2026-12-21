# host-setup: Generate Vega's dedicated grimoire SSH builder key and print its authorized_keys line

usage() {
  cat <<'EOF'
Usage: host-setup-morning-builder [--status]

Generate Vega's dedicated passphrase-less SSH key for the 05:00 KST morning
build pipeline and print the restricted authorized_keys line to add on grimoire.

Options:
  --status    Show builder SSH key and timer status (plus grimoire connectivity when root)
  -h, --help  Show this help message
EOF
}

mode="setup"
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --status)
      mode="status"
      shift
      ;;
    *)
      printf 'host-setup-morning-builder: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

builder_dir="/var/lib/vega-morning-build"
key_path="$builder_dir/grimoire_ed25519"
pub_path="${key_path}.pub"
grimoire_target="jungblee@grimoire.tail6e4506.ts.net"
auth_restrictions="no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty"

print_auth_line() {
  local pubkey
  pubkey="$(cat "$pub_path")"
  printf '\nAdd this single line to %s:~/.ssh/authorized_keys:\n' "$grimoire_target"
  printf '  %s %s\n' "$auth_restrictions" "$pubkey"
}

probe_grimoire() {
  ssh \
    -i "$key_path" \
    -o IdentitiesOnly=yes \
    -o BatchMode=yes \
    -o ForwardAgent=no \
    -o StrictHostKeyChecking=accept-new \
    -o ConnectTimeout=10 \
    -- "$grimoire_target" true >/dev/null 2>&1
}

if [[ "$mode" == "status" ]]; then
  ok=0
  if [[ -s "$pub_path" ]]; then
    printf 'Builder SSH key:  present (%s)\n' "$pub_path"
  else
    printf 'Builder SSH key:  missing (%s)\n' "$pub_path"
    ok=1
  fi

  if systemctl is-enabled --quiet vega-morning-build.timer 2>/dev/null; then
    printf 'Morning timer:    enabled (05:00 Asia/Seoul)\n'
  else
    printf 'Morning timer:    disabled\n'
    ok=1
  fi

  if [[ "$(id -u)" -eq 0 && -s "$key_path" ]]; then
    if probe_grimoire; then
      printf 'grimoire SSH:     reachable (%s)\n' "$grimoire_target"
    else
      printf 'grimoire SSH:     not reachable or key not enrolled yet (%s)\n' "$grimoire_target"
      ok=1
    fi
  fi

  exit "$ok"
fi

if [[ "$(id -u)" -ne 0 ]]; then
  exec sudo "$0"
fi

umask 077
install -d -m 0755 -o root -g root "$builder_dir"

if [[ ! -s "$key_path" ]]; then
  printf 'Generating dedicated grimoire builder SSH key at %s...\n' "$key_path"
  ssh-keygen -q -t ed25519 -N "" -C "vega-morning-builder" -f "$key_path"
  chmod 0600 "$key_path"
  chmod 0644 "$pub_path"
fi

print_auth_line

if probe_grimoire; then
  printf '\nVerified: %s accepted Vega builder SSH key.\n' "$grimoire_target"
else
  printf '\nNot yet accepted by %s (or grimoire is currently offline).\n' "$grimoire_target"
  printf 'After adding the line above on grimoire, re-run: sudo host-setup morning-builder --status\n'
fi
