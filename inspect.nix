# A lazy browsing view of the actual merged configurations, for nix-inspect.
# Pass completed configurations explicitly for other callers or isolated checks.
{
  # Use the tracked checkout, excluding .direnv, .jj and other ignored state.
  configurations ? (builtins.getFlake "git+file://${toString ./.}").nixosConfigurations,
}:
let
  # Search package names without discarding duplicates or original list order.
  # Opening the package list evaluates names; paths and versions stay lazy.
  packageGroups =
    packages:
    builtins.groupBy (package: package.name) (
      builtins.genList (
        index:
        let
          package = builtins.elemAt packages index;
        in
        {
          inherit index;
          name = package.name or (builtins.baseNameOf (toString package));
          version = package.version or null;
          path = toString package;
        }
      ) (builtins.length packages)
    );
in
{
  # nix-inspect's existing NixOS/Home Manager bookmarks use this root.
  nixosConfigurations = configurations;

  hosts = builtins.mapAttrs (
    _: nixos:
    let
      hasHome =
        (nixos.options ? home-manager)
        && (nixos.options.home-manager ? users)
        && (nixos.options.home-manager.users.valueMeta.attrs ? jungblee);
      # The evaluated user submodule includes its actual values and definitions.
      home =
        if hasHome then nixos.options.home-manager.users.valueMeta.attrs.jungblee.configuration else null;
    in
    {
      system = nixos.config;
      home = if hasHome then home.config else null;
      options = {
        system = nixos.options;
        home = if hasHome then home.options else null;
      };
      packages = {
        system = packageGroups nixos.config.environment.systemPackages;
        home = if hasHome then packageGroups home.config.home.packages else { };
      };
    }
  ) configurations;
}
