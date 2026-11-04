{ lib, pkgs, ... }:
{
  # Fish is an implementation dependency of the Nushell completer, not a
  # second interactive shell policy.
  home.packages = [ pkgs.fish ];

  # Bash is only a user-scoped login trampoline. Program integrations belong
  # to Nushell and must not make the trampoline stateful.
  home.shell.enableBashIntegration = false;

  programs = {
    bash = {
      enable = true;
      enableCompletion = false;
      # Explicit order 500 stays after forwarded-agent.nix (mkOrder 400) so
      # SSH_AUTH_SOCK is re-pointed before exec replaces Bash with Nushell.
      initExtra = lib.mkOrder 500 ''
        # Home Manager has already returned from non-interactive Bash above.
        # From Nushell, use `bash --norc` when an explicit recovery shell is
        # needed without re-entering this trampoline.
        # Start Nushell only for a human interactive terminal. Zed and other
        # tools may start interactive Bash without a TTY to capture the login
        # environment.
        if [[ -t 0 && -t 1 && -z "''${BASH_EXECUTION_STRING-}" && "''${TERM-}" != dumb ]]; then
          exec ${lib.getExe pkgs.nushell}
        fi
      '';
    };

    carapace = {
      enable = true;
      # The generated integration installs a second external completer. The
      # dispatcher in nushell-core.nu owns completion policy.
      enableNushellIntegration = false;
    };

    # Nushell is the sole interactive owner of directory transitions. Keep the
    # Bash trampoline and Fish completion helper free of direnv hooks.
    direnv = {
      enable = true;
      enableBashIntegration = false;
      enableFishIntegration = false;
      enableNushellIntegration = true;
      enableZshIntegration = false;
      nix-direnv.enable = true;
    };

    eza.enable = true;
    fzf.enable = true;

    nushell = {
      enable = true;
      # Load Home Manager session variables directly in Nushell (matching the
      # 26.11+ default) so both Ghostty-launched and SSH/tmux sessions see them.
      loadSessionVariables = true;

      # Zoxide is enabled below; bind cd/cdi alongside its integration.
      shellAliases = {
        cd = "z";
        cdi = "zi";
      };

      extraConfig = builtins.readFile ./nushell-core.nu;
    };

    zoxide = {
      enable = true;
      enableNushellIntegration = true;
    };
  };
}
