{
  niriHomeModule,
  niriNixosModule,
  noctaliaGreeterModule,
  noctaliaGreeterPackage,
  noctaliaHomeModule,
  noctaliaPackage,
  stylixHomeModule,
  zenPackage,
}:
let
  userName = "jungblee";

  # Share semantic appearance values here while concrete consumers resolve
  # their packages at the workstation boundary.
  appearance = {
    colorScheme = "gruvbox-light";
    cursor = {
      name = "Maple";
      size = 64;
    };
    fonts = {
      monospace = "Sarasa Term J";
      sansSerif = "Sarasa Gothic J";
      emoji = "Noto Color Emoji";
    };
    icons.light = "WhiteSur";
  };
in
{ config, ... }:
let
  ownerAccount = config.users.users.${userName} or { };
  ownerHome = config.home-manager.users.${userName} or { };
in
{
  imports = [
    niriNixosModule
    noctaliaGreeterModule
    (import ./browser-vault.nix { inherit userName zenPackage; })
    (import ./fingerprint.nix { inherit userName; })
    (import ./system.nix { inherit appearance noctaliaGreeterPackage; })
    (import ./onepassword-ssh-signer.nix { inherit userName; })
  ];

  # The account capsule and the workstation are independent owners. Assert
  # only the relationship between them; the facade owns the remaining pairing.
  assertions = [
    {
      assertion = builtins.hasAttr userName config.users.users && (ownerAccount.isNormalUser or false);
      message = "The Torvalds workstation requires Jungblee's user capsule.";
    }
    {
      assertion = ownerHome.programs.yazi.enable or false;
      message = "The Torvalds workstation requires Yazi from Jungblee's shared Home environment.";
    }
  ];

  # A workstation is one deployment capability: its system integration and
  # graphical Home configuration must not be activated independently. Its
  # Home modules use the host package set; concrete external packages that
  # must stay pinned are passed directly rather than reconstructed by overlay.
  home-manager.useGlobalPkgs = true;
  home-manager.users.${userName}.imports = [
    niriHomeModule
    stylixHomeModule
    noctaliaHomeModule
    (import ./home { inherit appearance noctaliaPackage; })
  ];
}
