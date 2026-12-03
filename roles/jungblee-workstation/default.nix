{
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  flectarMailPackage,
  grokBotPackage,
  lucioleHomeModule,
  luciolePackage,
  niriFloatCtlPackage,
  niriHomeModule,
  niriNixosModule,
  niriPackage,
  niriWindowRules,
  noctaliaGreeterModule,
  noctaliaHomeModule,
  noctaliaPackage,
  stylixHomeModule,
  t3CodePackage,
  zenPackage,
  agenixNixosModule,
}:
let
  userName = "jungblee";

  # Share only semantic appearance values inside this exact persona role.
  # Each consumer selects ordinary packages from its host package set.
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
{ config, pkgs, ... }:
let
  ownerAccount = config.users.users.${userName} or { };
  ownerHome = config.home-manager.users.${userName} or { };
  hostSetupGuiApps = pkgs.writeShellApplication {
    name = "host-setup-gui-apps";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.procps
    ];
    runtimeEnv = {
      HOST_NAME = config.networking.hostName;
    };
    text = builtins.readFile ./host-setup-gui-apps.sh;
  };
in
{
  imports = [
    niriNixosModule
    noctaliaGreeterModule
    (import ./browser-vault.nix { inherit zenPackage; })
    (import ./system.nix { inherit luciolePackage niriPackage; })
    (import ./greeter.nix { cursor = appearance.cursor; })
    ./input-method.nix
    ./onepassword.nix
    (import ./t3.nix {
      inherit
        codexPackage
        antigravityPackage
        claudeCodePackage
        t3CodePackage
        userName
        ;
    })
    (import ./fastmail-secrets.nix {
      inherit agenixNixosModule userName;
      # Set enrollment once fastmail-jmap-{notify,mail}.age are encrypted with
      # roles/jungblee-workstation/fastmail-agenix-rules.nix.
      enrollment = null;
    })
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
    # Scope these actual dependencies to this persona's Home modules. Imports
    # remain static; they never depend on module arguments during resolution.
    _module.args = {
      inherit
        appearance
        flectarMailPackage
        grokBotPackage
        luciolePackage
        niriFloatCtlPackage
        niriPackage
        niriWindowRules
        noctaliaPackage
        ;
      t3CodeDesktopPackage = t3CodePackage.desktop;
    };
    home.packages = [
      hostSetupGuiApps
    ];
    imports = [
      niriHomeModule
      stylixHomeModule
      noctaliaHomeModule
      lucioleHomeModule
      ../../home/workstation.nix
    ];
  };
}
