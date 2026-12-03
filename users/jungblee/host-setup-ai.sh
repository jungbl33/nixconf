# host-setup: Authenticate Codex, Claude Code, and Antigravity (agy) CLIs
usage() {
  cat <<'EOF'
Usage: host-setup-ai [--status] [--codex] [--claude] [--agy] [--force]

Check or sign in to Codex, Claude Code, and Antigravity (agy) for this user.
When no selector flag is passed, all installed CLIs are checked/configured.

Options:
  --status            Check login/token state without prompting
  --codex             Restrict check/login to Codex CLI
  --claude            Restrict check/login to Claude Code CLI
  --agy, --antigravity  Restrict check/login to Antigravity (agy CLI + T3 token)
  --force             Re-run interactive login even if already authenticated
  -h, --help          Show this help
EOF
}

mode="setup"
want_codex=false
want_claude=false
want_agy=false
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
    --agy|--antigravity)
      want_agy=true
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

agy_bin="${ANTIGRAVITY_BIN:-$(command -v agy 2>/dev/null || true)}"

if [[ "$want_codex" == "false" && "$want_claude" == "false" && "$want_agy" == "false" ]]; then
  want_codex=true
  want_claude=true
  if [[ -n "$agy_bin" ]]; then
    want_agy=true
  fi
fi

if [[ "$mode" == "status" && "$force" == "true" ]]; then
  printf 'host-setup-ai: --status cannot be combined with --force\n' >&2
  exit 2
fi

if [[ -n "${T3CODE_HOME_OVERRIDE:-}" ]]; then
  t3_state_dir="$T3CODE_HOME_OVERRIDE"
elif [[ "$(uname -n)" == "orion" ]]; then
  t3_state_dir="$HOME/.local/state/t3code/orion"
else
  t3_state_dir="$HOME/.t3"
fi

codex_ok() {
  "$CODEX_BIN" login status </dev/null >/dev/null 2>&1
}

claude_ok() {
  local json=""
  json="$("$CLAUDE_BIN" auth status </dev/null 2>/dev/null || true)"
  [[ -n "$json" ]] && jq -e '.loggedIn == true' >/dev/null 2>&1 <<<"$json"
}

agy_cli_ok() {
  [[ -n "$agy_bin" ]] && "$agy_bin" usage </dev/null >/dev/null 2>&1
}

agy_t3_token_path() {
  local matches=()
  shopt -s nullglob
  matches=("$t3_state_dir"/userdata/providers/antigravity/*/antigravity-acp/antigravity-oauth-token)
  shopt -u nullglob
  local f=""
  for f in "${matches[@]}"; do
    if [[ -s "$f" ]]; then
      printf '%s\n' "$f"
      return 0
    fi
  done
  return 1
}

report_status() {
  local ok=0
  if [[ "$want_codex" == "true" ]]; then
    local codex_out=""
    if codex_out="$("$CODEX_BIN" login status </dev/null 2>&1)"; then
      codex_out="${codex_out//$'\n'/ }"
      printf 'codex:     logged in (%s)\n' "${codex_out:-ok}"
    else
      codex_out="${codex_out//$'\n'/ }"
      printf 'codex:     not logged in (%s)\n' "${codex_out:-unavailable}"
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
      printf 'claude:    logged in (authMethod=%s)\n' "$auth_method"
    else
      printf 'claude:    not logged in (authMethod=%s)\n' "$auth_method"
      ok=1
    fi
  fi
  if [[ "$want_agy" == "true" ]]; then
    if [[ -z "$agy_bin" ]]; then
      printf 'agy CLI:   missing from PATH\n'
      ok=1
    elif agy_cli_ok; then
      printf 'agy CLI:   logged in\n'
    else
      printf "agy CLI:   not signed in (run 'host-setup ai --agy')\n"
      ok=1
    fi

    local t3_tok=""
    if t3_tok="$(agy_t3_token_path)"; then
      printf 'agy (T3):  token present (%s)\n' "$t3_tok"
    else
      printf 'agy (T3):  not signed in (T3 UI -> Settings -> Providers -> Antigravity -> Sign in)\n'
      ok=1
    fi
  fi
  return "$ok"
}

if [[ "$mode" == "status" ]]; then
  rc=0
  report_status || rc=$?
  exit "$rc"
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

if [[ "$want_agy" == "true" ]]; then
  if [[ -z "$agy_bin" ]]; then
    printf 'host-setup-ai: agy binary not found on PATH.\n' >&2
  elif [[ "$force" == "true" ]] || ! agy_cli_ok; then
    printf 'Launching agy for Google sign-in (press Ctrl-D twice after signing in to return)...\n'
    "$agy_bin" || true
  fi
  if ! agy_t3_token_path >/dev/null 2>&1; then
    printf '\nNote: T3 Antigravity OAuth is stored separately from standalone agy CLI.\n'
    printf 'Open T3 Code -> Settings -> Providers -> select host -> Antigravity -> Sign in.\n\n'
  fi
fi

report_status
