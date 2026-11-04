{
  avenPackage,
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  hardwareModules,
  homeManagerModule,
  agenixNixosModule,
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
    (import ../../profiles/tailscale-https.nix {
      inherit agenixNixosModule;
      hostIdentityPath = "/etc/age/host.key";
      t3ProxyPort = 3773;
    })
    (import ../../users/jungblee {
      inherit
        avenPackage
        codexPackage
        antigravityPackage
        claudeCodePackage
        homeManagerModule
        ;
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
    # Follow the shared workstation latest-kernel policy.
    kernelPackages = pkgs.linuxPackages_latest;
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
    };
  };

  services.xserver.videoDrivers = [ "nvidia" ];
  services.bootvine.enable = true;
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

  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "host-setup-sober";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.flatpak
        pkgs.gnugrep
      ];
      text = builtins.readFile ./host-setup-sober.sh;
    })
  ];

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
