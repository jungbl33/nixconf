{
  lib,
  orion,
  pkgs,
  torvalds,
}:
let
  orionHome = orion.config.home-manager.users.jungblee;
  torvaldsHome = torvalds.config.home-manager.users.jungblee;

  direnvContract =
    home:
    home.programs.direnv.enable
    && home.programs.direnv.nix-direnv.enable
    && home.programs.direnv.enableNushellIntegration
    && !home.programs.direnv.enableBashIntegration
    && !home.programs.direnv.enableFishIntegration
    && !home.programs.direnv.enableZshIntegration;

  results = [
    {
      label = "Orion Nushell-only nix-direnv integration";
      assertion = direnvContract orionHome;
    }
    {
      label = "Torvalds Nushell-only nix-direnv integration";
      assertion = direnvContract torvaldsHome;
    }
    {
      label = "fail-closed project environment";
      assertion =
        builtins.readFile ../.envrc == ''
          nix_direnv_disallow_fallback
          use flake
        '';
    }
    {
      label = "direnv cache exclusion";
      assertion = builtins.elem ".direnv/" (lib.splitString "\n" (builtins.readFile ../.gitignore));
    }
  ];
  failed = map (result: result.label) (builtins.filter (result: !result.assertion) results);
in
pkgs.runCommand "project-shell-contract" { } ''
  ${
    if failed == [ ] then
      ""
    else
      throw "Project-shell contracts failed: ${lib.concatStringsSep ", " failed}"
  }
  touch "$out"
''
