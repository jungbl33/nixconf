{
  codexPackage,
  claudeCodePackage,
  hardwareModules,
  homeManagerModule,
  jungbleeWorkstationRole,
  nixIndexDatabaseHomeModule,
}:
{
  imports = hardwareModules ++ [
    ./hardware-configuration.nix
    ./input.nix
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/tailscale-client.nix
    (import ../../users/jungblee {
      inherit codexPackage claudeCodePackage homeManagerModule;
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

  boot.loader = {
    systemd-boot.enable = true;
    efi.canTouchEfiVariables = true;
  };

  # The GX701GX has an Intel iGPU and an NVIDIA Turing dGPU. These IDs come
  # from the existing GX701GX configuration and are intentionally host-local.
  hardware.nvidia.prime = {
    intelBusId = "PCI:0:2:0";
    nvidiaBusId = "PCI:1:0:0";
  };
  hardware.enableAllFirmware = true;
  hardware.graphics.enable32Bit = true;

  networking = {
    hostName = "turing";
    networkmanager.enable = true;
  };
  services.resolved.enable = true;
  users.users.jungblee.extraGroups = [ "networkmanager" ];

  time.timeZone = "Asia/Seoul";

  nixpkgs.config.allowUnfree = true;

  home-manager = {
    useUserPackages = true;
    users.jungblee.home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
  };

  system.stateVersion = "26.05";
}
