{
  codexPackage,
  claudeCodePackage,
  hardwareModules,
  homeManagerModule,
  jungbleeWorkstationRole,
  nixIndexDatabaseHomeModule,
}:
{ lib, pkgs, ... }:
{
  imports = hardwareModules ++ [
    ./hardware-configuration.nix
    ./network.nix
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/tailscale-client.nix
    (import ../../users/jungblee {
      inherit codexPackage claudeCodePackage homeManagerModule;
      homeStateVersion = "25.05";
    })
    jungbleeWorkstationRole
    (import ../../profiles/workstation/gaming.nix {
      # The source Neuru deployment opened Steam and several game-server
      # ports. Prior exposure does not establish a current network
      # requirement, so Neumann starts closed and can opt into the smallest
      # proven exception.
      remotePlay = false;
      lanTransfers = false;
      dedicatedServer = false;
    })
    (import ../../profiles/workstation/package-search.nix {
      inherit nixIndexDatabaseHomeModule;
    })
  ];

  boot = {
    # Preserve the source Neuru deployment's kernel track while the migrated
    # Neumann generation is validated on its NVIDIA hardware.
    kernelPackages = pkgs.linuxPackages_latest;
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
    };
  };

  services.xserver.videoDrivers = [ "nvidia" ];
  hardware = {
    graphics.enable32Bit = true;
    nvidia = {
      modesetting.enable = true;
      open = true;
      nvidiaSettings = true;
      powerManagement.enable = true;
    };
  };

  networking.hostName = "neumann";

  # Sober is distributed through Flathub; reuse the workstation's portals.
  services.flatpak.enable = true;

  virtualisation.virtualbox.host = {
    enable = true;
    # Use NAT without adding a host-only network to the host.
    addNetworkInterface = false;
  };
  users.users.jungblee.extraGroups = [ "vboxusers" ];

  time.timeZone = "Asia/Seoul";

  # Steam, NVIDIA, 1Password, and the workstation applications make unfree
  # software a visible host-level policy.
  nixpkgs.config.allowUnfree = true;

  home-manager = {
    useUserPackages = true;
    users.jungblee = {
      home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
      programs.noctalia.settings.idle = {
        behavior_order = lib.mkAfter [ "lock-and-suspend" ];
        behavior = {
          # Noctalia re-arms idle timers when the session locks.
          screen-off.locked_timeout = 60;
          lock-and-suspend = {
            enabled = true;
            timeout = 900;
            locked_timeout = 300;
            action = "lock_and_suspend";
          };
        };
      };
    };
  };

  # Keep the migration history of the source Neuru deployment.
  system.stateVersion = "25.05";
}
