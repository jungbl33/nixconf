{
  config,
  lib,
  pkgs,
  ...
}:
let
  onePassword = lib.getExe pkgs._1password-cli;
  osc = lib.getExe pkgs.osc;
  python = lib.getExe pkgs.python3;
  api42Script = "${config.home.homeDirectory}/Projects/42api/coalition_circles.py";
in
{
  # Orion has no dynamic theme provider, so Home Manager owns the complete
  # static Starship configuration for this host.
  programs.starship.settings = import ../../home/prompt-policy.nix {
    inherit lib pkgs;
  };

  # Orion provides Zed's remote settings without installing a graphical
  # client. Workstation clients install and manage their remote server.
  programs.zed-editor.package = null;

  # Keep account authentication separate from the project that consumes its
  # secrets. `--env` makes the session available to following commands in the
  # current Nushell without exposing its token in shell history.
  programs.nushell.extraConfig = lib.mkAfter ''
    def --env op-login [] {
      $env.OP_SESSION_my = (
        ${onePassword} signin --account my --raw
        | str trim
      )
    }

    def api42 [...args] {
      with-env {
        FT_CLIENT_ID: "op://Personal/Winter/username"
        FT_CLIENT_SECRET: "op://Personal/Winter/credential"
      } {
        ${onePassword} run --account my -- ${python} "${api42Script}" ...$args
      }
    }
  '';

  # Helix's built-in termcode provider can write OSC 52 but cannot read it.
  # The explicit provider makes Space-y and Space-p bidirectional through the
  # local Ghostty session; clipboard reads still require Ghostty approval.
  programs.helix.settings.editor."clipboard-provider".custom = {
    yank = {
      command = osc;
      args = [ "paste" ];
    };
    paste = {
      command = osc;
      args = [ "copy" ];
    };
  };

  # Exo remains a writable checkout. Nix supplies its host-side build tools;
  # mise installs the language versions declared by Exo itself. npm continues
  # to own the optional Obsidian Headless CLI.
  home = {
    packages =
      let
        hostSetupOnePassword = pkgs.writeShellApplication {
          name = "host-setup-onepassword";
          runtimeInputs = [
            pkgs._1password-cli
            pkgs.coreutils
            pkgs.jq
          ];
          text = ''
                        # host-setup: Enroll the 1Password CLI account on Orion
                        usage() {
                          cat <<'EOF'
            Usage: host-setup-onepassword [--status] [--force] [-- <op account add args...>]

            Enroll the 1Password CLI account on headless Orion so op-login and api42 can resolve
            secret references interactively.

            Options:
              --status    Check currently enrolled 1Password CLI accounts
              --force     Run 'op account add' even if an account is already configured
              -h, --help  Show this help and post-setup workflow

            After enrolling:
              op-login    # in Nushell: caches OP_SESSION_* for the current shell
              api42       # resolves Winter secret references and runs 42 API report
            EOF
                        }

                        mode="setup"
                        force=false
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
                              shift
                              extra_args+=("$@")
                              break
                              ;;
                            *)
                              extra_args+=("$1")
                              shift
                              ;;
                          esac
                        done

                        accounts_json="$(op account list --format=json 2>/dev/null || printf '[]')"
                        account_count="$(printf '%s\n' "$accounts_json" | jq 'length')"
                        has_my="$(printf '%s\n' "$accounts_json" | jq -r 'any(.[]; .shorthand == "my")')"

                        if [[ "$mode" == "status" ]]; then
                          printf "Enrolled 1Password CLI accounts: %s (shorthand 'my': %s)\n" "$account_count" "$has_my"
                          if [[ "$account_count" -gt 0 ]]; then
                            printf '%s\n' "$accounts_json" | jq -r '.[] | "  - \(.shorthand // "-") (\(.url // "-"), \(.email // "-"))"'
                          fi
                          if [[ "$has_my" == "true" ]]; then
                            exit 0
                          fi
                          printf "Run 'host-setup-onepassword' to enroll account 'my'.\n"
                          exit 1
                        fi

                        if [[ "$has_my" == "true" && "$force" == "false" && ''${#extra_args[@]} -eq 0 ]]; then
                          printf "1Password CLI account 'my' is already enrolled (%s total account(s)):\n" "$account_count"
                          printf '%s\n' "$accounts_json" | jq -r '.[] | "  - \(.shorthand // "-") (\(.url // "-"), \(.email // "-"))"'
                          printf "\nRun 'host-setup-onepassword --force' to add another, or in Nushell run:\n"
                          printf '  op-login\n  api42\n'
                          exit 0
                        fi

                        op account add "''${extra_args[@]}"
                        printf '\nNext in Nushell:\n  op-login\n  api42\n'
          '';
        };
      in
      [
        hostSetupOnePassword
        pkgs._1password-cli
        pkgs.gcc
        pkgs.gnumake
        pkgs.mise
        pkgs.nodejs_22
        pkgs.osc
        pkgs.pkg-config
      ];
    sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];
  };
}
