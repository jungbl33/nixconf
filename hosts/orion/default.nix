{
  codexPackage,
  claudeCodePackage,
  bbPackage,
  herdrPackage,
  t3CodePackage,
  homeManagerModule,
}:
{
  imports = [
    ./hardware.nix
    ./memory.nix
    (import ./secondbrain-runtime.nix { inherit codexPackage; })
    (import ./activity-capture-runtime.nix { inherit codexPackage; })
    (import ./t3-runtime.nix {
      inherit codexPackage t3CodePackage;
    })
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/sshd-policy.nix
    ../../profiles/tailscale-client.nix
    (import ./t3-tailscale-ingress.nix {
      inherit t3CodePackage;
    })
    (import ../../users/jungblee {
      inherit codexPackage claudeCodePackage homeManagerModule;
      homeStateVersion = "26.05";
    })
    # BB and Herdr remain package-only evaluation capabilities. T3's active
    # lifecycle is owned separately by the host-local t3-runtime capsule.
    ({ ... }: {
      home-manager.users.jungblee.home.packages = [
        bbPackage
        herdrPackage
      ];
    })
  ];

  boot.loader.grub = {
    enable = true;
    device = "/dev/vda";
  };

  networking = {
    hostName = "orion";
    useDHCP = false;
    interfaces.ens3.ipv4.addresses = [
      {
        address = "91.200.242.43";
        prefixLength = 24;
      }
    ];
    defaultGateway = "91.200.242.1";
    nameservers = [ "8.8.8.8" ];
  };

  time.timeZone = "Asia/Seoul";
  users.motd = "Welcome to orion — declared, locked, and tracked.";

  # Orion is headless: allow the CLI package without pulling in the desktop
  # app or its local authentication integration.
  nixpkgs.config.allowUnfreePredicate = package: (package.pname or null) == "1password-cli";

  # Orion's user manager owns more than one independent persistent lifecycle
  # (Obsidian Sync and T3), so linger belongs to the host rather than either
  # application capsule.
  users.users.jungblee.linger = true;

  # Deployment history and local paths belong to this Home instance, not to
  # the reusable personal environment behind the Jungblee capsule. File
  # ownership conflicts fail activation and are migrated explicitly.
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    users.jungblee = {
      imports = [ ./home.nix ];
      home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
    };
  };

  # Root-login policy is a host decision. Password login remains forbidden by
  # the shared SSH policy; an out-of-band root key may still be provisioned.
  services.openssh.settings.PermitRootLogin = "prohibit-password";

  system.stateVersion = "26.05";
}
