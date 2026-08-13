{ pkgs, ... }:
{
  imports = [
    ./editor.nix
    ./forwarded-agent.nix
    ./shell.nix
    ./vcs.nix
  ];

  # Identity, deployment history, and host paths belong to the concrete user
  # capsule. This module is only Jungblee's shared interactive environment.
  home = {
    packages = with pkgs; [
      dust
      fd
      python3
      tree
    ];
  };

  programs = {
    bat.enable = true;
    btop.enable = true;
    fastfetch = {
      enable = true;
      # Orion's stable pin predates the fastfetch package split.
      package = pkgs.fastfetch-unwrapped or pkgs.fastfetch.minimal;
    };
    ripgrep.enable = true;
  };
}
