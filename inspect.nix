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
      # The evaluated user submodule includes its actual values and definitions.
      home = nixos.options.home-manager.users.valueMeta.attrs.jungblee.configuration;
    in
    {
      system = nixos.config;
      home = home.config;
      options = {
        system = nixos.options;
        home = home.options;
      };
      packages = {
        system = packageGroups nixos.config.environment.systemPackages;
        home = packageGroups home.config.home.packages;
      };
    }
  ) configurations;
}
