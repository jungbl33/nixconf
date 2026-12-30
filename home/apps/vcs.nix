{
  lib,
  pkgs,
  ...
}:
let
  hostSetupGh = pkgs.writeShellApplication {
    name = "host-setup-gh";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gh
    ];
    text = builtins.readFile ./host-setup-gh.sh;
  };
in
{
  # Jujutsu invokes the Watchman CLI for large working-copy snapshots.
  home.packages = [
    pkgs.watchman
    hostSetupGh
  ];

  programs = {
    gh.enable = true;

    jujutsu = {
      enable = true;
      settings = lib.foldl' lib.recursiveUpdate { } [
        (builtins.fromTOML (builtins.readFile ./jj-base.toml))
        (builtins.fromTOML (builtins.readFile ./jj-identity.toml))
        (builtins.fromTOML (builtins.readFile ./jj-signing.toml))
      ];
    };

    jjui = {
      enable = true;
      settings = builtins.fromTOML (builtins.readFile ./jjui.toml);
    };

    lazygit.enable = true;

    nushell.shellAliases.jjbla = "jj b l -a";
  };
}
