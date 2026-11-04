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
      hasHjem =
        (nixos.options ? hjem)
        && (nixos.options.hjem ? users)
        && (nixos.options.hjem.users.valueMeta.attrs ? jungblee);
      hasHome =
        (nixos.options ? home-manager)
        && (nixos.options.home-manager ? users)
        && (nixos.options.home-manager.users.valueMeta.attrs ? jungblee);
      # The evaluated user submodule includes its actual values and definitions.
      user =
        if hasHjem then
          nixos.options.hjem.users.valueMeta.attrs.jungblee.configuration
        else if hasHome then
          nixos.options.home-manager.users.valueMeta.attrs.jungblee.configuration
        else
          null;
      userPackages =
        if hasHjem then
          user.config.packages
        else if hasHome then
          user.config.home.packages
        else
          [ ];
    in
    {
      system = nixos.config;
      home = if user != null then user.config else null;
      options = {
        system = nixos.options;
        home = if user != null then user.options else null;
      };
      packages = {
        system = packageGroups nixos.config.environment.systemPackages;
        home = if user != null then packageGroups userPackages else { };
      };
    }
  ) configurations;
}
