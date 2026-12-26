{
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  hardwareModules,
  homeManagerModule,
  agenixNixosModule,
  jungbleeWorkstationRole,
  nixIndexDatabaseHomeModule,
}:
{ pkgs, ... }:
{
  imports = hardwareModules ++ [
    ./hardware-configuration.nix
    ./input.nix
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/tailscale-client.nix
    (import ../../profiles/tailscale-https.nix {
      inherit agenixNixosModule;
      hostIdentityPath = "/etc/age/host.key";
    })
    (import ../../users/jungblee {
      inherit
        codexPackage
        antigravityPackage
        claudeCodePackage
        homeManagerModule
        ;
      homeStateVersion = "26.05";
    })
    jungbleeWorkstationRole
    (import ../../profiles/workstation/gaming.nix {
      remotePlay = false;
      lanTransfers = false;
      dedicatedServer = false;
    })
    ./memory.nix
    (import ../../profiles/workstation/package-search.nix {
      inherit nixIndexDatabaseHomeModule;
    })
    ./power.nix
  ];

  boot.kernelPackages = pkgs.linuxPackages_latest;
  boot.loader = {
    timeout = 1;
    systemd-boot.enable = true;
    efi.canTouchEfiVariables = true;
  };

  services.bootvine.enable = true;

  # The GX701GX has an Intel iGPU and an NVIDIA Turing dGPU. These IDs come
  # from the existing GX701GX configuration and are intentionally host-local.
  hardware.nvidia.prime = {
    intelBusId = "PCI:0:2:0";
    nvidiaBusId = "PCI:1:0:0";
  };
  # Match neumann and torvalds: linux-firmware, sof-firmware, alsa-firmware,
  # and Intel microcode cover the GX701GX. enableAllFirmware pulls unfree
  # MacBook facetimehd (unar -> gnustep-base) and nixos-hardware's legacy
  # intel-ocl download that the laptop does not need.
  hardware.enableRedistributableFirmware = true;
  hardware.graphics.enable32Bit = true;

  networking.hostName = "turing";

  time.timeZone = "Asia/Seoul";

  nixpkgs.config.allowUnfree = true;

  home-manager = {
    useUserPackages = true;
    users.jungblee.home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
  };

  system.stateVersion = "26.05";
}
