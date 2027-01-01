{
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  hardwareModule,
  diskoNixosModule,
  preservationNixosModule,
  hjemModule,
  agenixNixosModule,
  jungbleeWorkstationRole,
  nixIndexDatabaseNixosModule,
}:
{ lib, pkgs, ... }:
{
  imports = [
    hardwareModule
    diskoNixosModule
    preservationNixosModule
    ./disko.nix
    ../../roles/jungblee-workstation/preservation.nix
    ./hardware-configuration.nix
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/tailscale-client.nix
    (import ../../profiles/tailscale-https.nix {
      inherit agenixNixosModule;
      hostIdentityPath = "/etc/age/host.key";
      dnsSecretEnrollment = {
        file = ./tailscale-cloudflare-dns.age;
        recipients = (import ./tailscale-agenix-rules.nix)."tailscale-cloudflare-dns.age".publicKeys;
      };
    })
    (import ../../users/jungblee {
      inherit
        codexPackage
        antigravityPackage
        claudeCodePackage
        hjemModule
        ;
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
      inherit nixIndexDatabaseNixosModule;
    })
    ./power.nix
  ];

  # Preserve the firmware default previously supplied by the hardware scan.
  hardware.enableRedistributableFirmware = lib.mkDefault true;
  boot.kernelPackages = pkgs.linuxPackages_latest;
  boot.loader = {
    timeout = 1;
    systemd-boot = {
      enable = true;
      consoleMode = "max";
      editor = false;
    };
    efi.canTouchEfiVariables = true;
  };

  # Use NixOS's module and cached package for the workstation boot console.
  services.bootvine.enable = true;

  networking.hostName = "torvalds";

  time.timeZone = "Asia/Seoul";

  # Steam and 1Password make unfree software a visible host-level policy.
  nixpkgs.config.allowUnfree = true;

  # First activation backs up pre-existing unmanaged files to `.backup-*`;
  # incremental switches refuse to overwrite locally modified managed targets.
  hjem = {
    clobberByDefault = false;
    users.jungblee = {
      environment.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
      programs.noctalia.settings.idle = {
        behavior_order = lib.mkAfter [ "lock-and-suspend" ];
        behavior.lock-and-suspend = {
          enabled = true;
          timeout = 900;
          action = "lock_and_suspend";
        };
      };
    };
  };

  system.stateVersion = "26.05";
}
