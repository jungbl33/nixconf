{
  codexPackage,
  claudeCodePackage,
  grokBotPackage,
  bbPackage,
  herdrPackage,
  t3CodePackage,
  homeManagerModule,
}:
{ pkgs, ... }:
{
  imports = [
    ./hardware.nix
    ./memory.nix
    ./desktop-session.nix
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

  boot.kernelPackages = pkgs.linuxPackages_latest;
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

  time.timeZone = "Asia/Seoul";
  users.motd = "Welcome to orion — declared, locked, and tracked.";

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
      home.sessionVariables.NH_FLAKE = "/home/jungblee/nixconf";
      home.packages = [
        grokBotPackage
        pkgs.google-chrome
      ];

      # Grok Bot signs in through an external browser on this same desktop.
      xdg.mimeApps = {
        enable = true;
        defaultApplications = {
          "text/html" = [ "google-chrome.desktop" ];
          "x-scheme-handler/http" = [ "google-chrome.desktop" ];
          "x-scheme-handler/https" = [ "google-chrome.desktop" ];
          "x-scheme-handler/grokbot" = [ "grok-bot.desktop" ];
          "x-scheme-handler/sand" = [ "grok-bot.desktop" ];
          "x-scheme-handler/t3code" = [ "com.t3tools.T3Code.desktop" ];
        };
      };
      # Reuse LightDM/Xfce's session startup; routing stays an app preference.
      xdg.autostart = {
        enable = true;
        entries = [ "${grokBotPackage}/share/applications/grok-bot.desktop" ];
      };
    };
  };

  # Root-login policy is a host decision. Password login remains forbidden by
  # the shared SSH policy; an out-of-band root key may still be provisioned.
  services.openssh.settings.PermitRootLogin = "prohibit-password";

  system.stateVersion = "26.05";
}
