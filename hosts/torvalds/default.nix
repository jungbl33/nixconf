{
  codexPackage,
  hardwareModule,
  homeManagerModule,
  workstationModule,
}:
{
  imports = [
    hardwareModule
    ./hardware-configuration.nix
    ../../profiles/baseline.nix
    (import ../../users/jungblee {
      inherit codexPackage homeManagerModule;
      homeStateVersion = "26.05";
    })
    workstationModule
    (import ./gaming.nix {
      # Opening these ports is a network-trust decision, not a prerequisite
      # for running Steam on an intermittently untrusted laptop network.
      remotePlay = false;
      lanTransfers = false;
      dedicatedServer = false;
    })
    ./memory.nix
    ./power.nix
  ];

  boot.loader = {
    systemd-boot.enable = true;
    efi.canTouchEfiVariables = true;
  };

  networking = {
    hostName = "torvalds";
    networkmanager.enable = true;
  };
  users.users.jungblee.extraGroups = [ "networkmanager" ];

  time.timeZone = "Asia/Seoul";

  # Steam and 1Password make unfree software a visible host-level policy.
  nixpkgs.config.allowUnfree = true;

  # The workstation owns graphical Home Manager policy. User-package
  # installation and this deployment's path stay visible here.
  # File ownership conflicts fail activation and are migrated explicitly.
  home-manager = {
    useUserPackages = true;
    users.jungblee.home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
  };

  system.stateVersion = "26.05";
}
