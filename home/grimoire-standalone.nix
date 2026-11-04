{
  lib,
  pkgs,
  ...
}:
let
  oscExe = lib.getExe pkgs.osc;
in
{
  imports = [
    ./apps/helix/base.nix
    ./apps/zed/base.nix
    ./apps/nushell.nix
    ./apps/tmux.nix
  ];

  # Standalone Home Manager environment for the shared club NixOS host
  # `grimoire`. Intentionally omits forwarded SSH agent plumbing, `grimoire`
  # client wrappers, AI agent CLIs/policies, secret/auth tooling (1Password,
  # gh, SSH signing), and watchman so shared-host boundaries stay intact and
  # every package substitutes directly from cache.nixos.org (`Trusted: 0`).
  home = {
    username = "jungblee";
    homeDirectory = "/home/jungblee";
    stateVersion = "26.11";

    packages =
      (import ./language-policy.nix).sharedLanguageTools pkgs
      ++ (with pkgs; [
        dust
        fd
        ghostty.terminfo
        osc
        python3
        tree
      ]);
  };

  programs = {
    home-manager.enable = true;

    git = {
      enable = true;
      settings.user = {
        name = "jungblee";
        email = "jungblee@student.42gyeongsan.kr";
      };
    };

    # Headless host without Noctalia: Home Manager owns static Starship config.
    starship = {
      enable = true;
      enableBashIntegration = false;
      enableNushellIntegration = true;
      settings = import ./prompt-policy.nix {
        inherit lib pkgs;
      };
      presets = [ ];
    };

    yazi = {
      enable = true;
      shellWrapperName = "y";
      enableNushellIntegration = true;
    };

    bat.enable = true;
    btop.enable = true;
    fastfetch = {
      enable = true;
      package = pkgs.fastfetch-unwrapped;
    };
    ripgrep.enable = true;

    # Provide Zed Remote language/LSP settings without installing a GUI client.
    zed-editor.package = null;

    # Enable bidirectional OSC 52 clipboard in Helix through Ghostty over SSH.
    helix.settings.editor."clipboard-provider".custom = {
      yank = {
        command = oscExe;
        args = [ "paste" ];
      };
      paste = {
        command = oscExe;
        args = [ "copy" ];
      };
    };

    # Local VCS ergonomics without 1Password SSH signing, push-main, gh, or
    # watchman on the shared host.
    jujutsu = {
      enable = true;
      settings = lib.recursiveUpdate (builtins.fromTOML (builtins.readFile ./apps/jj-base.toml)) (
        builtins.fromTOML (builtins.readFile ./apps/jj-identity.toml)
      );
    };

    jjui = {
      enable = true;
      settings = builtins.fromTOML (builtins.readFile ./apps/jjui.toml);
    };

    lazygit.enable = true;

    nushell.shellAliases.jjbla = "jj b l -a";
  };
}
