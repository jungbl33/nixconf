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

  # Hosts can share rendered files. Exercise each distinct shell config once.
  workstationHomes = map (entry: entry.host.config.home-manager.users.jungblee) workstations;
  nuConfig = home: home.home.file."${home.programs.nushell.configDir}/config.nu".source;
  bashrcs = lib.unique (
    map (home: home.home.file.".bashrc".source) (workstationHomes ++ [ orionHome ])
  );

  workstationResults =
    { name, host }:
    let
      home = host.config.home-manager.users.jungblee;
      index = home.programs.nix-index;
      homePackageNames = packageNames home;
      systemPackageNames = map packageName host.config.environment.systemPackages;
    in
    [
      {
        label = "${name} Nushell-only nix-index integration";
        assertion =
          index.enable
          && index.enableNushellIntegration
          && !index.enableBashIntegration
          && !index.enableFishIntegration
          && !index.enableZshIntegration;
      }
      {
        label = "${name} database-wrapped package ownership";
        assertion =
          lib.hasPrefix "nix-index-with-full-db" (packageName index.package)
          && builtins.elem index.package home.home.packages
          && home.programs.nix-index-database.comma.enable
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
        !orionHome.programs.nix-index.enable
        && !hasPackagePrefix "nix-index-with-" orionPackageNames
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
    export HOME="$PWD/home"
    mkdir -p "$HOME"

    # Loading .bashrc catches both inline definitions and sourced handlers.
    for bashrc in ${lib.escapeShellArgs bashrcs}; do
      ${lib.getExe pkgs.bashInteractive} --noprofile --rcfile "$bashrc" -ic '
        if declare -F command_not_found_handle; then
          echo "Bash unexpectedly installed a command-not-found handler" >&2
          exit 1
        fi
      '
    done

    # An empty HOME has no user index. Exercise the hook against the packaged DB.
    ${lib.concatMapStringsSep "\n" (config: ''
      ${lib.getExe pkgs.nushell} --no-config-file -c '
        source ${config}
        let suggestion = (do $env.config.hooks.command_not_found "hello")
        if not ($suggestion | str contains "nixpkgs#hello") {
          error make { msg: "Nushell could not find hello in the packaged index" }
        }
      '
    '') (lib.unique (map nuConfig workstationHomes))}
    ${lib.getExe pkgs.nushell} --no-config-file -c '
      source ${nuConfig orionHome}
      if $env.config.hooks.command_not_found? != null {
        error make { msg: "Orion unexpectedly installed a command-not-found hook" }
      }
    '
    touch "$out"
  ''
