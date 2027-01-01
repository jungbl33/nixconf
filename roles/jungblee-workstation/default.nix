{
  avenDesktopPackage,
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  jmapMailPluginSource,
  lucioleHjemModule,
  luciolePackage,
  niriFloatCtlPackage,
  niriPackage,
  niriWindowRules,
  noctaliaGreeterModule,
  noctaliaHjemModule,
  noctaliaPackage,
  t3CodePackage,
  zenPackage,
  agenixNixosModule,
  ardiaPackage,
}:
let
  userName = "jungblee";

  # Share only semantic appearance values inside this exact persona role.
  # Each consumer selects ordinary packages from its host package set.
  appearance = {
    cursor = {
      name = "Maple";
      size = 64;
    };
    fonts = {
      monospace = "Sarasa Term J";
      sansSerif = "Sarasa Gothic J";
      emoji = "Noto Color Emoji";
      applicationSize = 12;
      terminalSize = 12;
    };
    icons.light = "WhiteSur";
  };
in
{
  config,
  lib,
  pkgs,
  ...
}:
let
  ownerAccount = config.users.users.${userName} or { };
  ownerHjem = config.hjem.users.${userName} or { };
  wifiHelper = import ../../home/desktop/noctalia-wifi-helper { inherit pkgs; };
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
    noctaliaGreeterModule
    (import ./browser-vault.nix { inherit zenPackage; })
    (import ./aven.nix { inherit avenDesktopPackage userName; })
    (import ./system.nix { inherit appearance luciolePackage niriPackage; })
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
    (import ./jmap-mail-secrets.nix {
      inherit agenixNixosModule userName;
    })
    (import ./backup.nix {
      inherit userName;
    })
    (import ./guest.nix {
      inherit
        appearance
        ardiaPackage
        lucioleHjemModule
        luciolePackage
        niriPackage
        niriWindowRules
        noctaliaHjemModule
        noctaliaPackage
        wifiHelper
        ;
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
      assertion = builtins.any (pkg: (pkg.pname or (lib.getName pkg)) == "yazi") (
        ownerHjem.packages or [ ]
      );
      message = "Jungblee's workstation role requires Yazi from the shared Hjem environment.";
    }
  ];

  # This is Jungblee's exact P7 persona composition, not a reusable option
  # interface or feature catalogue. Only the graphical NixOS integration and
  # its Hjem session form an atomic capability; the nested Hjem modules are
  # explicit persona selections.
  hjem.users.${userName} = {
    _module.args = {
      inherit
        appearance
        jmapMailPluginSource
        luciolePackage
        niriFloatCtlPackage
        niriPackage
        niriWindowRules
        noctaliaPackage
        ;
      t3CodeDesktopPackage = t3CodePackage.desktop;
    };
    packages = [
      hostSetupGuiApps
      ardiaPackage
      wifiHelper.helperPackage
    ];
    # Keep jungblee's built-in Noctalia network bar widget while exposing the
    # lightweight Wi-Fi helper panel on demand (System -> More -> f) for 42
    # 802.1X (system-ca-certs=no) and optional temporary memory-only connections.
    programs.noctalia.settings = {
      plugins = {
        enabled = [ "jungbl33/wifi-helper" ];
        source = [
          {
            name = "wifi-helper";
            kind = "path";
            location = "${wifiHelper.pluginSource}";
            enabled = true;
          }
        ];
      };
      plugin_settings."jungbl33/wifi-helper" = {
        memory_only = false;
        helper_command = lib.getExe wifiHelper.helperPackage;
      };
    };
    imports = [
      noctaliaHjemModule
      lucioleHjemModule
      ../../home/workstation.nix
    ];
  };
}
