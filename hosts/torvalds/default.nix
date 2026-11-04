{
  avenPackage,
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  hardwareModule,
  homeManagerModule,
  agenixNixosModule,
  jungbleeWorkstationRole,
  nixIndexDatabaseHomeModule,
}:
{ lib, pkgs, ... }:
{
  imports = [
    hardwareModule
    ./hardware-configuration.nix
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/tailscale-client.nix
    (import ../../profiles/tailscale-https.nix {
      inherit agenixNixosModule;
      hostIdentityPath = "/etc/age/host.key";
      t3ProxyPort = 3773;
      dnsSecretEnrollment = {
        file = ./tailscale-cloudflare-dns.age;
        recipients = (import ./tailscale-agenix-rules.nix)."tailscale-cloudflare-dns.age".publicKeys;
      };
    })
    (import ../../users/jungblee {
      inherit
        avenPackage
        codexPackage
        antigravityPackage
        claudeCodePackage
        homeManagerModule
        ;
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

  # Use NixOS's module and cached package for the workstation boot console.
  services.bootvine.enable = true;

  networking.hostName = "torvalds";

  time.timeZone = "Asia/Seoul";

  # Steam and 1Password make unfree software a visible host-level policy.
  nixpkgs.config.allowUnfree = true;

  # The workstation owns graphical Home Manager policy. User-package
  # installation and this deployment's path stay visible here.
  # File ownership conflicts fail activation and are migrated explicitly.
  home-manager = {
    useUserPackages = true;
    users.jungblee = {
      home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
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
