# host-setup: Authenticate GitHub CLI (gh) for git and PR workflows
usage() {
  cat <<'EOF'
Usage: host-setup-gh [--status] [--force] [-- <gh auth login args...>]

Check or configure GitHub CLI (gh) authentication on this host.

Options:
  --status    Show 'gh auth status' and exit non-zero if not logged in
  --force     Re-run 'gh auth login' even when already authenticated
  -h, --help  Show this help
EOF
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
      printf 'host-setup-gh: unknown argument: %s (use -- to forward gh auth login flags)\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$mode" == "status" && ( "$force" == "true" || "$saw_double_dash" == "true" ) ]]; then
  printf 'host-setup-gh: --status cannot be combined with --force or extra arguments\n' >&2
  exit 2
fi

if [[ "$mode" == "status" ]]; then
  if gh auth status </dev/null; then
    exit 0
  fi
  printf "\nRun 'host-setup gh' to sign in to GitHub CLI.\n"
  exit 1
fi

if [[ "$(id -u)" -eq 0 ]]; then
  printf 'host-setup-gh: run without sudo so gh credentials stay user-owned.\n' >&2
  exit 1
fi

if [[ "$force" == "false" && ${#extra_args[@]} -eq 0 ]] && gh auth status </dev/null >/dev/null 2>&1; then
  gh auth status </dev/null
  printf "\nGitHub CLI is already authenticated (use --force to re-authenticate).\n"
  exit 0
fi

gh auth login "${extra_args[@]}"
gh auth status </dev/null
