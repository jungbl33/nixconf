{
  ghosttyPackage,
  grokBotPackage,
  niriHomeModule,
  niriNixosModule,
  noctaliaGreeterModule,
  noctaliaGreeterPackage,
  noctaliaHomeModule,
  noctaliaPackage,
  fcitx5MozcPackage,
  stylixHomeModule,
  t3CodeDesktopPackage,
  zenPackage,
}:
let
  userName = "jungblee";

  # Share semantic appearance values inside this exact persona role while its
  # concrete consumers resolve packages at the composition boundary.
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
    (import ./system.nix {
      inherit appearance noctaliaGreeterPackage fcitx5MozcPackage;
    })
    (import ./onepassword.nix { inherit userName; })
  ];

  users.users.${userName}.extraGroups = [ "networkmanager" ];

  # The account capsule and Jungblee's workstation role are independent
  # owners. Assert only their relationship; the role owns the graphical pair.
  assertions = [
    {
      assertion = builtins.hasAttr userName config.users.users && (ownerAccount.isNormalUser or false);
      message = "Jungblee's workstation role requires Jungblee's user capsule.";
    }
    {
      assertion = ownerHome.programs.yazi.enable or false;
      message = "Jungblee's workstation role requires Yazi from the shared Home environment.";
    }
  ];

  # This is Jungblee's exact P7 persona composition, not a reusable option
  # interface or feature catalogue. Only the graphical NixOS integration and
  # its Home session form an atomic capability; the nested Home modules are
  # explicit persona selections. They use the host package set, while external
  # packages that must stay pinned are passed directly instead of reconstructed
  # by an overlay.
  home-manager.useGlobalPkgs = true;
  home-manager.users.${userName} = {
    _module.args = { inherit grokBotPackage t3CodeDesktopPackage; };
    programs.ghostty.package = ghosttyPackage;
    imports = [
      niriHomeModule
      stylixHomeModule
      noctaliaHomeModule
      (import ./home {
        inherit
          appearance
          noctaliaPackage
          zenPackage
          ;
      })
    ];
  };
}
