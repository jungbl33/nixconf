{ pkgs, ... }:
{
  imports = [
    ./language-tools.nix
    ./apps/helix/base.nix
    ./apps/zed/base.nix
    ./forwarded-agent.nix
    ./apps/nushell.nix
    ./apps/tmux.nix
    ./apps/vcs.nix
  ];

  # Identity, deployment history, and host paths belong to the concrete user
  # capsule. This module is only Jungblee's shared interactive environment.
  home = {
    file = {
      ".claude/CLAUDE.md".source = ./agent-reply-policy.md;
      ".codex/AGENTS.md".source = ./agent-reply-policy.md;
      ".gemini/AGENTS.md".source = ./agent-reply-policy.md;
    };
    packages = with pkgs; [
      dust
      fd
      python3
      tree
    ];
  };

  programs = {
    starship = {
      enable = true;
      enableBashIntegration = false;
      enableNushellIntegration = true;
      settings = { };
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
  };
}
