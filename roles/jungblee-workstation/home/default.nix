{
  appearance,
  noctaliaPackage,
  zenPackage,
}:
let
  communityThemeIds = import ./theme/community-inventory.nix;
in
{
  # Keep the module paired with our pinned Noctalia package; Home Manager moved its module here.
  disabledModules = [ "programs/noctalia" ];

  imports = [
    (import ./session.nix { inherit communityThemeIds zenPackage; })
    (import ./dynamic-theme.nix {
      inherit appearance communityThemeIds noctaliaPackage;
    })
    ./noctalia-ui.nix
    ./apps.nix
    (import ./development.nix { inherit appearance; })
    ./remote-access.nix
  ];
}
