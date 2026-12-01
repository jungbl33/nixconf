{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  hosts = [
    {
      name = "Neumann";
      host = neumann;
    }
    {
      name = "Orion";
      host = orion;
    }
    {
      name = "Torvalds";
      host = torvalds;
    }
    {
      name = "Turing";
      host = turing;
    }
  ];

  direnvContract =
    home:
    home.programs.direnv.enable
    && home.programs.direnv.nix-direnv.enable
    && home.programs.direnv.enableNushellIntegration
    && !home.programs.direnv.enableBashIntegration
    && !home.programs.direnv.enableFishIntegration
    && !home.programs.direnv.enableZshIntegration;

  results = map (entry: {
    label = "${entry.name} Nushell-only nix-direnv integration";
    assertion = direnvContract entry.host.config.home-manager.users.jungblee;
  }) hosts;
  failed = map (result: result.label) (builtins.filter (result: !result.assertion) results);
in
pkgs.runCommand "project-shell-contract" { nativeBuildInputs = [ pkgs.gitMinimal ]; } ''
  ${
    if failed == [ ] then
      ""
    else
      throw "Project-shell contracts failed: ${lib.concatStringsSep ", " failed}"
  }
  cp ${../.gitignore} .gitignore
  git init --quiet
  if ! git -c core.excludesFile=/dev/null check-ignore --quiet -- .direnv/cache; then
    echo ".direnv cache must be ignored" >&2
    exit 1
  fi
  touch "$out"
''
