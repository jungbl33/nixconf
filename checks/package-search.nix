{
  lib,
  orion,
  pkgs,
  torvalds,
}:
let
  orionHome = orion.config.home-manager.users.jungblee;
  torvaldsHome = torvalds.config.home-manager.users.jungblee;

  packageName = package: package.pname or (lib.getName package);
  packageNames = home: map packageName home.home.packages;
  orionPackageNames = packageNames orionHome;
  torvaldsPackageNames = packageNames torvaldsHome;
  orionSystemPackageNames = map packageName orion.config.environment.systemPackages;
  torvaldsSystemPackageNames = map packageName torvalds.config.environment.systemPackages;
  hasPackagePrefix = prefix: names: lib.any (name: lib.hasPrefix prefix name) names;

  results = [
    {
      label = "Torvalds nix-index database integration";
      assertion =
        torvaldsHome.programs.nix-index.enable && torvaldsHome.programs.nix-index-database.comma.enable;
    }
    {
      label = "Torvalds Nushell-only command-not-found integration";
      assertion =
        torvaldsHome.programs.nix-index.enableNushellIntegration
        && !torvaldsHome.programs.nix-index.enableBashIntegration
        && !torvaldsHome.programs.nix-index.enableFishIntegration
        && !torvaldsHome.programs.nix-index.enableZshIntegration;
    }
    {
      label = "Torvalds comma cache policy";
      assertion = torvaldsHome.home.sessionVariables.COMMA_CACHING == "1";
    }
    {
      label = "database-wrapped package ownership";
      assertion =
        hasPackagePrefix "nix-index-with-full-db" torvaldsPackageNames
        && hasPackagePrefix "comma-with-db" torvaldsPackageNames
        && !builtins.elem "nix-index" torvaldsPackageNames
        && !builtins.elem "comma" torvaldsPackageNames
        && !builtins.elem "nix-index" torvaldsSystemPackageNames
        && !builtins.elem "comma" torvaldsSystemPackageNames;
    }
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
