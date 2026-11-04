{
  avenPackage,
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  grokBotPackage,
  bbPackage,
  herdrPackage,
  t3CodePackage,
  homeManagerModule,
  agenixNixosModule,
  rexNixosModule,
}:
{ lib, pkgs, ... }:
let
  orionContract = import ./secondbrain/contract.nix { inherit lib; };
in
{
  imports = [
    ./hardware.nix
    (import ./aven.nix { inherit avenPackage; })
    ./memory.nix
    (import ./grok-bot.nix { inherit grokBotPackage; })
    ./desktop-session.nix
    rexNixosModule
    (import ./secondbrain/secondbrain-runtime.nix { inherit codexPackage; })
    (import ./activity-capture/activity-capture-runtime.nix { inherit codexPackage; })
    (import ./t3/t3-runtime.nix {
      inherit
        codexPackage
        antigravityPackage
        claudeCodePackage
        t3CodePackage
        agenixNixosModule
        ;
      extraPathPackages = [ avenPackage ];
    })
    ../../profiles/baseline.nix
    ../../profiles/nix-ld.nix
    ../../profiles/sshd-policy.nix
    ../../profiles/tailscale-client.nix
    (import ../../profiles/tailscale-https.nix {
      inherit agenixNixosModule;
      dnsSecretEnrollment = {
        file = ./aven-cloudflare-dns.age;
        recipients = (import ./aven-agenix-rules.nix)."aven-cloudflare-dns.age".publicKeys;
      };
    })
    (import ../../users/jungblee {
      inherit
        codexPackage
        antigravityPackage
        claudeCodePackage
        homeManagerModule
        ;
      homeStateVersion = "26.05";
      t3StateRel = orionContract.t3StateRelative;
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

  services.tailscale = {
    useRoutingFeatures = "server";
    extraSetFlags = [ "--advertise-exit-node" ];
  };

  # The iPhone client reaches this account through Tailscale HTTPS.
  services.rex.loginServer = {
    enable = true;
    accounts.jungblee.principals = [ "tailscale:dlwjdqls0828@gmail.com" ];
    defaults."tailscale:dlwjdqls0828@gmail.com" = "jungblee";
    tailscaleServe = {
      enable = true;
      httpsPort = 7297;
    };
  };

  time.timeZone = "Asia/Seoul";
  users.motd = "Welcome to orion — declared, locked, and tracked.";
  nix.settings.auto-optimise-store = true;

  # Allow only the selected unfree packages from Orion's Nixpkgs.
  nixpkgs.config.allowUnfreePredicate =
    package:
    builtins.elem (package.pname or null) [
      "1password-cli"
      "google-chrome"
    ];

  # Exo owns a self-modifying checkout and runs its sandbox through Docker.
  # Keep that daemon inside Jungblee's user namespace instead of granting the
  # root-equivalent access carried by the system Docker socket.
  virtualisation.docker.rootless = {
    enable = true;
    setSocketVariable = true;
  };

  # Orion's user manager owns more than one independent persistent lifecycle
  # (Obsidian Sync, T3, and rootless Docker), so linger belongs to the host
  # rather than any application capsule.
  users.users.jungblee.linger = true;

  # Deployment history and local paths belong to this Home instance, not to
  # the reusable personal environment behind the Jungblee capsule. File
  # ownership conflicts fail activation and are migrated explicitly.
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    users.jungblee = {
      imports = [ ./home.nix ];
      # BB and Herdr remain Orion-only evaluation packages.
      home.packages = [
        bbPackage
        herdrPackage
      ];
      home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
    };
  };

  # Orion's 59 GiB VPS root disk cannot hold five parallel unstable closures.
  programs.nh.clean.extraArgs = pkgs.lib.mkForce "--keep 2 --keep-since 3d --no-direnv";

  # Root-login policy is a host decision. Password login remains forbidden by
  # the shared SSH policy; an out-of-band root key may still be provisioned.
  services.openssh.settings.PermitRootLogin = "prohibit-password";

  system.stateVersion = "26.05";
}
