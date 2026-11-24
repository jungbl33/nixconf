{
  codexPackage,
  claudeCodePackage,
  hardwareModule,
  homeManagerModule,
  jungbleeWorkstationRole,
  nixIndexDatabaseHomeModule,
}:
{ pkgs, ... }:
{
  imports = [
    hardwareModule
    ./hardware-configuration.nix
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/tailscale-client.nix
    (import ../../users/jungblee {
      inherit codexPackage claudeCodePackage homeManagerModule;
      homeStateVersion = "26.05";
    })
    jungbleeWorkstationRole
    # Biometric authority is a Torvalds host decision. Its implementation
    # consumes the Noctalia lockscreen supplied by the workstation role.
    ./fingerprint.nix
    (import ../../profiles/workstation/gaming.nix {
      # Opening these ports is a network-trust decision, not a prerequisite
      # for running Steam on an intermittently untrusted laptop network.
      remotePlay = false;
      lanTransfers = false;
      dedicatedServer = false;
    })
    ./memory.nix
    (import ../../profiles/workstation/package-search.nix {
      inherit nixIndexDatabaseHomeModule;
    })
    ./power.nix
    # Opt in only while comparing desktops; each specialisation is also built
    # during a normal system update.
    # ./desktop-matrix-specialisation.nix
  ];

  boot.kernelPackages = pkgs.linuxPackages_latest;
  boot.loader = {
    systemd-boot = {
      enable = true;
      consoleMode = "max";
      editor = false;
    };
    efi.canTouchEfiVariables = true;
  };

  # Use NixOS's module and cached package for the workstation boot console.
  services.bootvine.enable = true;
  environment.systemPackages = [ pkgs.bootvine ];

  networking.hostName = "torvalds";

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
