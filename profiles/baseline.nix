{ config, pkgs, ... }:
let
  hostSetup = pkgs.writeShellApplication {
    name = "host-setup";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
    ];
    text = ''
      # host-setup: list or run host-specific post-switch setup commands
      usage() {
        local host_name
        host_name="$(uname -n)"
        printf 'Available host setup commands on %s:\n\n' "$host_name"
        list_commands
        printf '\nUsage:\n'
        printf '  host-setup                 List setup commands available on this host\n'
        printf '  host-setup <name> [args]   Run host-setup-<name> (or full command name)\n'
        printf '  host-setup help <name>     Show detailed steps and flags for a command\n'
        printf '  host-setup <name> --help   Same as above\n'
      }

      list_commands() {
        local -A descriptions=()
        local -a path_dirs=()
        local dir target name desc

        IFS=: read -r -a path_dirs <<< "''${PATH:-}"
        for dir in "''${path_dirs[@]}"; do
          [[ -d "$dir" ]] || continue
          for target in "$dir"/host-setup-*; do
            [[ -f "$target" && -x "$target" ]] || continue
            name="''${target##*/}"
            [[ -z "''${descriptions[$name]:-}" ]] || continue
            desc="$(sed -n 's/^[[:space:]]*# host-setup: //p; T; q' "$target")"
            if [[ -z "$desc" ]]; then
              desc="(no description)"
            fi
            descriptions["$name"]="$desc"
          done
        done

        if [[ ''${#descriptions[@]} -eq 0 ]]; then
          printf '  (no host-setup-* commands found on PATH)\n'
          return 0
        fi

        local -a sorted_names=()
        mapfile -t sorted_names < <(printf '%s\n' "''${!descriptions[@]}" | LC_ALL=C sort)
        for name in "''${sorted_names[@]}"; do
          printf '  %-26s %s\n' "$name" "''${descriptions[$name]}"
        done
      }

      resolve_command() {
        local raw="$1"
        local short="''${raw#host-setup-}"
        if [[ -z "$short" || "$short" == */* ]]; then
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
        help)
          shift
          if [[ $# -eq 0 ]]; then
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
    '';
  };
in
{
  # Fleet-wide operator contract: every host exposes the same base locale,
  # terminal knowledge, Nix workflow, recovery tools, and bounded GC policy.
  # Keep this assembly intact while every real host adopts it as one result;
  # extract a narrower profile only after a host independently omits or changes
  # one of those decisions or gives it a different lifecycle owner.
  environment.systemPackages = [
    hostSetup
    pkgs.git
    pkgs.vim
    pkgs.nix-inspect
    # SSH from Ghostty needs this on headless hosts too; ncurses already covers tmux.
    pkgs.ghostty.terminfo
  ];
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    accept-flake-config = true;
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Default agent cache for all clients. The named operator's additional
    # daemon rights belong to the user capsule; other users need this allowlist.
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
    require-sigs = true;
    show-trace = true;
    trusted-substituters = [ "https://cache.numtide.com" ];
    # A colocated Jujutsu repository routinely makes Git report a dirty tree.
    warn-dirty = false;
  };

  assertions = [
    {
      assertion = config.nix.settings.accept-flake-config == true;
      message = "The fleet workflow must accept flake-provided Nix configuration without a per-command flag.";
    }
    {
      assertion = config.nix.settings.require-sigs == true;
      message = "The fleet trust policy must require signatures for substituted paths.";
    }
  ];

  programs.nh = {
    enable = true;
    clean = {
      enable = true;
      # Preserve project environments and input sources between visits.
      extraArgs = "--keep 5 --keep-since 7d --no-direnv";
    };
  };
}
