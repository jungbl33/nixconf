# host-setup: list, inspect, or run host-specific post-switch setup commands
usage() {
  local host_name
  host_name="$(uname -n)"
  printf 'Available host setup commands on %s:\n\n' "$host_name"
  list_commands
  printf '\nUsage:\n'
  printf '  host-setup                 List setup commands available on this host\n'
  printf '  host-setup status          Run --status across every host-setup-* command on this host\n'
  printf '  host-setup --status        Same as above\n'
  printf '  host-setup <name> [args]   Run host-setup-<name> (or full command name)\n'
  printf '  host-setup help <name>     Show detailed steps and flags for a command\n'
  printf '  host-setup <name> --help   Same as above\n'
}

discovered_names=()
declare -A descriptions=()

discover_commands() {
  discovered_names=()
  descriptions=()
  local -a path_dirs=()
  local dir target name desc

  IFS=: read -r -a path_dirs <<< "${PATH:-}"
  for dir in "${path_dirs[@]}"; do
    [[ -d "$dir" ]] || continue
    for target in "$dir"/host-setup-*; do
      [[ -f "$target" && -x "$target" ]] || continue
      name="${target##*/}"
      [[ "$name" =~ ^host-setup-[A-Za-z0-9._-]+$ ]] || continue
      [[ -z "${descriptions["$name"]:-}" ]] || continue
      desc="$(sed -n 's/^[[:space:]]*# host-setup: //p; T; q' "$target" 2>/dev/null || true)"
      if [[ -z "$desc" ]]; then
        desc="(no description)"
      fi
      descriptions["$name"]="$desc"
    done
  done

  if [[ ${#descriptions[@]} -gt 0 ]]; then
    mapfile -t discovered_names < <(printf '%s\n' "${!descriptions[@]}" | LC_ALL=C sort)
  fi
}

list_commands() {
  discover_commands
  if [[ ${#discovered_names[@]} -eq 0 ]]; then
    printf '  (no host-setup-* commands found on PATH)\n'
    return 0
  fi

  local name
  for name in "${discovered_names[@]}"; do
    printf '  %-26s %s\n' "$name" "${descriptions["$name"]}"
  done
}

run_status() {
  discover_commands
  if [[ ${#discovered_names[@]} -eq 0 ]]; then
    printf '(no host-setup-* commands found on PATH)\n'
    return 0
  fi

  local -A results=()
  local -a failed_short=()
  local name

  for name in "${discovered_names[@]}"; do
    printf '\n==> %s\n' "$name"
    if "$name" --status; then
      results["$name"]="PASS"
    else
      results["$name"]="FAIL"
      failed_short+=("${name#host-setup-}")
    fi
  done

  printf '\nSummary on %s:\n' "$(uname -n)"
  for name in "${discovered_names[@]}"; do
    printf '  [%s] %s\n' "${results["$name"]}" "$name"
  done

  if [[ ${#failed_short[@]} -gt 0 ]]; then
    printf "\nNext: run 'host-setup <name>' for: %s (or 'host-setup help <name>' for details).\n" "${failed_short[*]}"
    return 1
  fi
  return 0
}

resolve_command() {
  local raw="$1"
  local short="${raw#host-setup-}"
  if [[ ! "$short" =~ ^[A-Za-z0-9._-]+$ ]]; then
    printf 'host-setup: invalid command name: %s\n' "$raw" >&2
    return 127
  fi
  local cmd="host-setup-$short"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf "host-setup: unknown command '%s' on host '%s'\n" "$cmd" "$(uname -n)" >&2
    printf "Run 'host-setup' to list commands available on this host.\n" >&2
    return 127
  fi
  printf '%s\n' "$cmd"
}

if [[ $# -eq 0 ]]; then
  usage
  exit 0
fi

case "$1" in
  -h|--help|list|--list)
    usage
    exit 0
    ;;
  status|--status)
    if [[ $# -gt 1 ]]; then
      printf 'host-setup: unexpected arguments with %s\n' "$1" >&2
      usage >&2
      exit 2
    fi
    rc=0
    run_status || rc=$?
    exit "$rc"
    ;;
  help)
    shift
    if [[ $# -eq 0 || "$1" == "-h" || "$1" == "--help" ]]; then
      usage
      exit 0
    fi
    cmd="$(resolve_command "$1")"
    exec "$cmd" --help
    ;;
  -*)
    printf 'host-setup: unknown option: %s\n' "$1" >&2
    usage >&2
    exit 2
    ;;
  *)
    cmd="$(resolve_command "$1")"
    shift
    exec "$cmd" "$@"
    ;;
esac
