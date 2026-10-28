{
  appearance,
  noctaliaPackage,
  zenPackage,
}:
let
  communityThemeIds = import ./theme/community-inventory.nix;
in
{
  # Keep the upstream configuration module; Home Manager moved its competing module here.
  disabledModules = [ "programs/noctalia" ];

  # Bash loads Home Manager's session environment before handing over to Nushell.
  programs.nushell.loadSessionVariables = false;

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
