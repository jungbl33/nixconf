{
  codexPackage,
  claudeCodePackage,
  hardwareModule,
  homeManagerModule,
  jungbleeWorkstationRole,
  nixIndexDatabaseHomeModule,
  t3CodeDesktopPackage,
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
    users.jungblee.home.packages = [
      # Game-streaming client for Ritchie; Remmina remains the management client.
      pkgs.moonlight-qt
      # Client for Orion; the desktop-matrix specialisation inherits this app.
      # Local environment selection remains an app preference, not a service.
      t3CodeDesktopPackage
    ];
  };

  # Keep the normal generation as the small, known-good Niri/Noctalia
  # recovery path. The four-way compositor/shell experiment is a separate
  # boot entry and therefore cannot make the default desktop unbootable.
  specialisation."desktop-matrix" = {
    inheritParentConfig = true;
    configuration.imports = [ ./desktop-matrix.nix ];
  };

  system.stateVersion = "26.05";
}
