{
  codexPackage,
  claudeCodePackage,
  bbPackage,
  herdrPackage,
  homeManagerModule,
}:
{
  imports = [
    ./hardware.nix
    ./memory.nix
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/sshd-policy.nix
    (import ../../users/jungblee {
      inherit codexPackage claudeCodePackage homeManagerModule;
      homeStateVersion = "26.05";
    })
    # Orion owns the persistent agent runtime and BB server. Torvalds is a
    # remote control surface; its graphical role does not own these daemons.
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
