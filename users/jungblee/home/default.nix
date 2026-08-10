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
      tree
    ];
  };

  programs = {
    bat.enable = true;
    btop.enable = true;
    fastfetch = {
      enable = true;
      package = pkgs.fastfetch.minimal;
    };
    ripgrep.enable = true;
  };
}
