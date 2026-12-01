{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  orionHome = orion.config.home-manager.users.jungblee;
  workstations = [
    {
      name = "Neumann";
      host = neumann;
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

  packageName = package: package.pname or (lib.getName package);
  packageNames = home: map packageName home.home.packages;
  orionPackageNames = packageNames orionHome;
  orionSystemPackageNames = map packageName orion.config.environment.systemPackages;
  hasPackagePrefix = prefix: names: lib.any (name: lib.hasPrefix prefix name) names;

  workstationResults =
    { name, host }:
    let
      home = host.config.home-manager.users.jungblee;
      homePackageNames = packageNames home;
      systemPackageNames = map packageName host.config.environment.systemPackages;
    in
    [
      {
        label = "${name} nix-index database integration";
        assertion = home.programs.nix-index.enable && home.programs.nix-index-database.comma.enable;
      }
      {
        label = "${name} Nushell-only command-not-found integration";
        assertion =
          home.programs.nix-index.enableNushellIntegration
          && !home.programs.nix-index.enableBashIntegration
          && !home.programs.nix-index.enableFishIntegration
          && !home.programs.nix-index.enableZshIntegration;
      }
      {
        label = "${name} comma cache policy";
        assertion = home.home.sessionVariables.COMMA_CACHING == "1";
      }
      {
        label = "${name} database-wrapped package ownership";
        assertion =
          hasPackagePrefix "nix-index-with-full-db" homePackageNames
          && hasPackagePrefix "comma-with-db" homePackageNames
          && !builtins.elem "nix-index" homePackageNames
          && !builtins.elem "comma" homePackageNames
          && !builtins.elem "nix-index" systemPackageNames
          && !builtins.elem "comma" systemPackageNames;
      }
    ];

  results = (lib.concatMap workstationResults workstations) ++ [
    {
      label = "Orion package-search exclusion";
      assertion =
        !(orionHome.programs.nix-index.enable or false)
        && !(orionHome.home.sessionVariables ? COMMA_CACHING)
        && !hasPackagePrefix "nix-index-with-" orionPackageNames
        && !hasPackagePrefix "comma-with-db" orionPackageNames
        && !builtins.elem "nix-index" orionPackageNames
        && !builtins.elem "comma" orionPackageNames
        && !builtins.elem "nix-index" orionSystemPackageNames
        && !builtins.elem "comma" orionSystemPackageNames;
    }
  ];
  failed = map (result: result.label) (builtins.filter (result: !result.assertion) results);
in
pkgs.runCommand "package-search-contract" { } ''
  ${
    if failed == [ ] then
      ""
    else
      throw "Package-search contracts failed: ${lib.concatStringsSep ", " failed}"
  }
  touch "$out"
''
