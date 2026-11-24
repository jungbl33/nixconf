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
  ];
  failed = map (result: result.label) (builtins.filter (result: !result.assertion) results);
in
pkgs.runCommand "project-shell-contract" { nativeBuildInputs = [ pkgs.gitMinimal ]; } ''
  ${
    if failed == [ ] then
      ""
    else
      throw "Project-shell contracts failed: ${lib.concatStringsSep ", " failed}"
  }
  fallback_disabled=0
  used_flake=0
  nix_direnv_disallow_fallback() { fallback_disabled=1; }
  use() {
    if [[ "$fallback_disabled" != 1 || "$#" -eq 0 || "$#" -gt 2 || "$1" != flake || "''${2-.}" != . ]]; then
      echo ".envrc must disable fallback before loading the repository flake" >&2
      return 1
    fi
    used_flake=1
  }
  source ${../.envrc}
  test "$used_flake" = 1

  cp ${../.gitignore} .gitignore
  git init --quiet
  if ! git -c core.excludesFile=/dev/null check-ignore --quiet -- .direnv/cache; then
    echo ".direnv cache must be ignored" >&2
    exit 1
  fi
  touch "$out"
''
