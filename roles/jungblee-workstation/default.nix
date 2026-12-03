{
  avenDesktopPackage,
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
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
{
  config,
  lib,
  pkgs,
  ...
}:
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
  hostSetupAven = pkgs.writeShellApplication {
    name = "host-setup-aven";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
            # host-setup: Configure Aven client sync, enable sync daemon, or generate a device invite
            aven_bin=${lib.escapeShellArg (lib.getExe avenDesktopPackage)}

            usage() {
              cat <<'EOF'
      Usage: host-setup-aven [--status] [--invite] [--daemon-only] [--force]

      Enroll this workstation as an Aven sync client, enable sync, and install its
      user daemon, or generate an invitation for additional devices.

      Options:
        --status       Show sync.enabled setting and 'aven sync status'
        --invite       Run 'aven sync invite' to pair another laptop or phone
        --daemon-only  Enable sync and install/refresh the background daemon without sync setup
        --force        Re-run 'aven sync setup' even when sync.enabled is already true
        -h, --help     Show this help
      EOF
            }

            mode="setup"
            force=false

            while [[ $# -gt 0 ]]; do
              case "$1" in
                -h|--help)
                  usage
                  exit 0
                  ;;
                --status)
                  mode="status"
                  shift
                  ;;
                --invite)
                  mode="invite"
                  shift
                  ;;
                --daemon-only)
                  mode="daemon"
                  shift
                  ;;
                --force)
                  force=true
                  shift
                  ;;
                *)
                  printf 'host-setup-aven: unknown argument: %s\n' "$1" >&2
                  usage >&2
                  exit 2
                  ;;
              esac
            done

            case "$mode" in
              status)
                sync_enabled="$("$aven_bin" config get sync.enabled 2>/dev/null | tr -d '[:space:]' || true)"
                printf 'sync.enabled: %s\n' "''${sync_enabled:-unset}"
                "$aven_bin" sync status || true
                if [[ "$sync_enabled" == "true" ]]; then
                  exit 0
                fi
                exit 1
                ;;
              invite)
                exec "$aven_bin" sync invite
                ;;
              daemon)
                "$aven_bin" config set sync.enabled true
                exec "$aven_bin" daemon install
                ;;
              setup)
                sync_enabled="$("$aven_bin" config get sync.enabled 2>/dev/null | tr -d '[:space:]' || true)"
                if [[ "$sync_enabled" == "true" && "$force" == "false" ]]; then
                  printf "Aven client sync is already enabled (use --invite to add a device or --force to re-setup).\n"
                  exit 0
                fi
                "$aven_bin" sync setup
                "$aven_bin" config set sync.enabled true
                "$aven_bin" daemon install
                ;;
            esac
    '';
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
    home.packages = [ hostSetupAven ];
    wayland.windowManager.niri.settings.binds."Mod+A" = {
      _props = {
        repeat = false;
        hotkey-overlay-title = "Open Aven";
      };
      spawn = [ (lib.getExe avenDesktopPackage) ];
    };
  };
}
