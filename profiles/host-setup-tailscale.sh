# host-setup: Enroll this host into the tailnet via QR login

usage() {
  cat <<EOF
Usage: host-setup-tailscale [--status] [--force] [-- <tailscale up args...>]

Enroll this host ($(uname -n)) into the tailnet via interactive QR login.
Declared routing mode: $ROUTING_MODE (advertises exit node: $ADVERTISES_EXIT_NODE)

Options:
  --status    Show current tailnet connection and exit non-zero if not Running
  --force     Run 'sudo tailscale up --qr' even when already Running
  -h, --help  Show this help and post-enrollment notes

After QR enrollment:
EOF
  if [[ "$ADVERTISES_EXIT_NODE" == "true" ]]; then
    cat <<'EOF'
  - In Tailscale Admin Console -> Machines -> this host -> Edit route settings,
    approve "Use as exit node" and allow owner access to autogroup:internet.
EOF
  else
    cat <<'EOF'
  - Optional exit node via Orion:
      sudo tailscale set --exit-node orion
      sudo tailscale set --exit-node ""
EOF
  fi
}

run_as_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

print_exit_node_note() {
  if [[ "$ADVERTISES_EXIT_NODE" == "true" ]]; then
    printf '\nReminder: approve "Use as exit node" in Tailscale Admin Console -> Edit route settings\n'
    printf 'and permit autogroup:internet if ACLs are restricted.\n'
  fi
}

mode="setup"
force=false
saw_double_dash=false
extra_args=()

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
    --)
      saw_double_dash=true
      shift
      extra_args+=("$@")
      break
      ;;
    *)
      printf 'host-setup-tailscale: unknown argument: %s (use -- to forward tailscale up flags)\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && ( "$force" == "true" || "$saw_double_dash" == "true" ) ]]; then
  printf 'host-setup-tailscale: --status cannot be combined with --force or extra arguments\n' >&2
  exit 2
fi

backend_state="Unavailable"
if status_json="$(tailscale status --json 2>/dev/null)" \
  && parsed_state="$(jq -ers 'select(length == 1) | .[0].BackendState | strings' 2>/dev/null <<<"$status_json")"; then
  backend_state="$parsed_state"
else
  status_json=""
fi

if [[ "$mode" == "status" ]]; then
  printf 'Host: %s (routing=%s, advertises_exit_node=%s)\n' "$(uname -n)" "$ROUTING_MODE" "$ADVERTISES_EXIT_NODE"
  printf 'BackendState: %s\n' "$backend_state"
  if [[ -n "$status_json" ]]; then
    printf '%s\n' "$status_json" | jq -r '"Self: \(.Self.HostName // "-") (\(.Self.DNSName // "-")) IPs: \((.TailscaleIPs // []) | join(", "))"'
  fi
  print_exit_node_note
  if [[ "$backend_state" == "Running" ]]; then
    exit 0
  else
    exit 1
  fi
fi

if ! jq -e 'type == "array" and all(type == "string")' "$TAILSCALE_SET_FLAGS_FILE" >/dev/null; then
  printf 'host-setup-tailscale: invalid flags file: %s\n' "$TAILSCALE_SET_FLAGS_FILE" >&2
  exit 1
fi
mapfile -t extra_set_flags < <(jq -r '.[]' "$TAILSCALE_SET_FLAGS_FILE")

if [[ "$backend_state" == "Running" && "$force" == "false" && ${#extra_args[@]} -eq 0 ]]; then
  printf 'Tailscale is already enrolled and Running on %s.\n' "$(uname -n)"
  printf '%s\n' "$status_json" | jq -r '"Self: \(.Self.HostName // "-") (\(.Self.DNSName // "-")) IPs: \((.TailscaleIPs // []) | join(", "))"'
  if [[ ${#extra_set_flags[@]} -gt 0 ]]; then
    # Reconcile declared tailscale set flags even when already Running so a
    # retry after a failed second step completes without re-running QR login.
    run_as_root tailscale set "${extra_set_flags[@]}"
  fi
  printf 'Re-run with --force to invoke tailscale up --qr again.\n'
  print_exit_node_note
  exit 0
fi

run_as_root tailscale up --qr "${extra_args[@]}"
if [[ ${#extra_set_flags[@]} -gt 0 ]]; then
  run_as_root tailscale set "${extra_set_flags[@]}"
fi
print_exit_node_note
