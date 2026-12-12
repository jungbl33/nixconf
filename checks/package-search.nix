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

  workstationConfigs = map (
    { name, host }:
    let
      home = host.config.home-manager.users.jungblee;
    in
    {
      inherit name;
      nuConf = home.home.file."${home.xdg.configHome}/nushell/config.nu".source;
      bashrc = home.home.file.".bashrc".source;
    }
  ) workstations;
  orionNuConf = orionHome.home.file."${orionHome.xdg.configHome}/nushell/config.nu".source;

  workstationResults =
    { name, host }:
    let
      home = host.config.home-manager.users.jungblee;
      homePackageNames = packageNames home;
      systemPackageNames = map packageName host.config.environment.systemPackages;
    in
    [
      {
        label = "${name} database-wrapped package ownership";
        assertion =
          hasPackagePrefix "nix-index-with-full-db" homePackageNames
          && hasPackagePrefix "comma-with-db" homePackageNames
          && !builtins.elem "nix-index" homePackageNames
          && !builtins.elem "comma" homePackageNames
          && !hasPackagePrefix "nix-index-with-" systemPackageNames
          && !hasPackagePrefix "comma-with-db" systemPackageNames
          && !builtins.elem "nix-index" systemPackageNames
          && !builtins.elem "comma" systemPackageNames
          && (home.home.sessionVariables.COMMA_CACHING or null) == "1";
      }
    ];

  results = (lib.concatMap workstationResults workstations) ++ [
    {
      label = "Orion package-search exclusion";
      assertion =
        !hasPackagePrefix "nix-index-with-" orionPackageNames
        && !hasPackagePrefix "comma-with-db" orionPackageNames
        && !builtins.elem "nix-index" orionPackageNames
        && !builtins.elem "comma" orionPackageNames
        && !hasPackagePrefix "nix-index-with-" orionSystemPackageNames
        && !hasPackagePrefix "comma-with-db" orionSystemPackageNames
        && !builtins.elem "nix-index" orionSystemPackageNames
        && !builtins.elem "comma" orionSystemPackageNames
        && !(orionHome.home.sessionVariables ? COMMA_CACHING);
    }
  ];
  failed = map (result: result.label) (builtins.filter (result: !result.assertion) results);
in
if failed != [ ] then
  throw "Package-search contracts failed: ${lib.concatStringsSep ", " failed}"
else
  pkgs.runCommand "package-search-contract" { } ''
    ${lib.concatMapStringsSep "\n" (ws: ''
      if ! ${pkgs.gnugrep}/bin/grep -Eq 'nix-index-with-full-db.*/etc/profile\.d/command-not-found\.nu' \
        ${lib.escapeShellArg (toString ws.nuConf)}; then
        echo "${ws.name} Nushell config must load nix-index command-not-found hook" >&2
        exit 1
      fi
      if ${pkgs.gnugrep}/bin/grep -Fq -- 'command_not_found_handle' \
        ${lib.escapeShellArg (toString ws.bashrc)}; then
        echo "${ws.name} Bash config unexpectedly enables nix-index command-not-found" >&2
        exit 1
      fi
    '') workstationConfigs}
    if ${pkgs.gnugrep}/bin/grep -Eq 'command-not-found\.nu|nix-index' \
      ${lib.escapeShellArg (toString orionNuConf)}; then
      echo "Orion Nushell config unexpectedly includes nix-index" >&2
      exit 1
    fi
    touch "$out"
  ''
