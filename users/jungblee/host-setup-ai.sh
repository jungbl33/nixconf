# host-setup: Authenticate Codex and Claude Code CLIs
usage() {
  cat <<'EOF'
Usage: host-setup-ai [--status] [--codex] [--claude] [--force]

Check or sign in to the Codex and Claude Code CLIs for this user.
When neither --codex nor --claude is passed, both CLIs are checked/configured.

Options:
  --status    Check login state of selected CLI(s) without prompting
  --codex     Restrict check/login to Codex CLI
  --claude    Restrict check/login to Claude Code CLI
  --force     Re-run login flow even if already authenticated
  -h, --help  Show this help
EOF
}

mode="setup"
want_codex=false
want_claude=false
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
    --codex)
      want_codex=true
      shift
      ;;
    --claude)
      want_claude=true
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    *)
      printf 'host-setup-ai: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$want_codex" == "false" && "$want_claude" == "false" ]]; then
  want_codex=true
  want_claude=true
fi

if [[ "$mode" == "status" && "$force" == "true" ]]; then
  printf 'host-setup-ai: --status cannot be combined with --force\n' >&2
  exit 2
fi

codex_ok() {
  "$CODEX_BIN" login status </dev/null >/dev/null 2>&1
}

claude_ok() {
  local json=""
  json="$("$CLAUDE_BIN" auth status </dev/null 2>/dev/null || true)"
  [[ -n "$json" ]] && jq -e '.loggedIn == true' >/dev/null 2>&1 <<<"$json"
}

report_status() {
  local ok=0
  if [[ "$want_codex" == "true" ]]; then
    local codex_out=""
    if codex_out="$("$CODEX_BIN" login status </dev/null 2>&1)"; then
      codex_out="${codex_out//$'\n'/ }"
      printf 'codex:  logged in (%s)\n' "${codex_out:-ok}"
    else
      codex_out="${codex_out//$'\n'/ }"
      printf 'codex:  not logged in (%s)\n' "${codex_out:-unavailable}"
      ok=1
    fi
  fi
  if [[ "$want_claude" == "true" ]]; then
    local claude_json="" logged_in="false" auth_method="none"
    claude_json="$("$CLAUDE_BIN" auth status </dev/null 2>/dev/null || true)"
    if [[ -n "$claude_json" ]] && jq -e 'type == "object"' >/dev/null 2>&1 <<<"$claude_json"; then
      logged_in="$(jq -r '.loggedIn // false' <<<"$claude_json")"
      auth_method="$(jq -r '.authMethod // "none"' <<<"$claude_json")"
    fi
    if [[ "$logged_in" == "true" ]]; then
      printf 'claude: logged in (authMethod=%s)\n' "$auth_method"
    else
      printf 'claude: not logged in (authMethod=%s)\n' "$auth_method"
      ok=1
    fi
  fi
  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  report_status
  exit $?
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-ai: run as %s without sudo so CLI auth tokens stay user-owned.\n' "$USER_NAME" >&2
  exit 1
fi

if [[ "$want_codex" == "true" ]] && { [[ "$force" == "true" ]] || ! codex_ok; }; then
  "$CODEX_BIN" login
fi

if [[ "$want_claude" == "true" ]] && { [[ "$force" == "true" ]] || ! claude_ok; }; then
  "$CLAUDE_BIN" auth login
fi

report_status
