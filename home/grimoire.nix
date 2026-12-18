{ pkgs, ... }:
let
  # Shared AIS club NixOS compute host (14c/28t Xeon, 31 GiB RAM, 3 wheel users).
  # Never forward the operator's SSH agent to a multi-admin shared host, and keep
  # remote builds on-demand and core-capped without modifying grimoire's NixOS config.
  grimoireBuild = pkgs.writeShellApplication {
    name = "grimoire-build";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.openssh
    ];
    text = builtins.readFile ./grimoire-build.sh;
  };
in
{
  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    settings.grimoire = {
      HostName = "grimoire.tail6e4506.ts.net";
      User = "jungblee";
      ForwardAgent = false;
      ConnectTimeout = 10;
      ServerAliveInterval = 15;
      ServerAliveCountMax = 3;
    };
  };

  home.packages = [ grimoireBuild ];
}
