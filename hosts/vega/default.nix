{
  lib,
  pkgs,
  ...
}:
let
  operatorAuthorizedKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIObyLWrqdxvh8RNxAzKdwvcndApAK3Tu9KtQhcVvkgyk";
in
{
  imports = [
    ./hardware.nix
    ./memory.nix
    ./attic.nix
    ./morning-build.nix
    ./restic-server.nix
    ./mail.nix
    ../../profiles/baseline.nix
    ../../profiles/sshd-policy.nix
    ../../profiles/tailscale-client.nix
  ];

  # Verified live firmware mode is BIOS (SeaBIOS 1.16.3 on pc-i440fx).
  # GPT on /dev/vda carries a 1 MiB BIOS boot partition (bios_grub) for GRUB.
  boot.loader.grub = {
    enable = true;
    device = "/dev/vda";
  };
  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
  ];

  # Match the Virtio NIC by hardware MAC instead of predictable interface name,
  # and mark both gateways on-link because GreenCloud's IPv6 gateway sits
  # outside the assigned /64 prefix.
  networking = {
    hostName = "vega";
    useDHCP = false;
    useNetworkd = true;
    nameservers = [
      "8.8.8.8"
      "8.8.4.4"
      "2001:4860:4860::8888"
      "2001:4860:4860::8844"
    ];
  };

  systemd.network = {
    wait-online.anyInterface = true;
    networks."10-wan" = {
      matchConfig.MACAddress = "00:5f:c4:f1:4a:51";
      address = [
        "141.98.198.207/24"
        "2403:71c0:2000:147c::a/64"
      ];
      routes = [
        {
          Gateway = "141.98.198.1";
          GatewayOnLink = true;
        }
        {
          Gateway = "2403:71c0:2000::1";
          GatewayOnLink = true;
        }
      ];
      networkConfig.IPv6AcceptRA = false;
      linkConfig.RequiredForOnline = "routable";
    };
  };

  # Phase 1 keeps Vega as a lean infrastructure host without Home Manager or
  # AI agent CLIs, while keeping the same operator SSH key and trusted-user
  # boundary as the rest of the fleet.
  users.users.jungblee = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    shell = pkgs.bash;
    openssh.authorizedKeys.keys = [ operatorAuthorizedKey ];
  };

  # Keep key-only root SSH available for nixos-anywhere bootstrap and emergency
  # recovery (password auth stays disabled by profiles/sshd-policy.nix).
  users.users.root.openssh.authorizedKeys.keys = [ operatorAuthorizedKey ];
  services.openssh.settings.PermitRootLogin = "prohibit-password";

  nix.settings = {
    trusted-users = [ "jungblee" ];
    auto-optimise-store = true;
    # Morning all-host builds assemble workstation closures on Vega, so Vega
    # must trust noctalia.cachix.org alongside cache.numtide.com from baseline.
    extra-substituters = [ "https://noctalia.cachix.org" ];
    extra-trusted-public-keys = [
      "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
    ];
  };

  # Vega's OS disk (/dev/vda) is 60 GB; keep GC bounded like Orion while /srv
  # on /dev/vdb (2 TB) stays dedicated to backups, caches, and services.
  programs.nh.clean.extraArgs = lib.mkForce "--keep 2 --keep-since 3d --no-direnv";

  # Production mail ingress (mx.jungbl33.com for Stalwart MX/JMAP/Admin,
  # mail.jungbl33.com for Bulwark webmail).
  vega.mail = {
    mailDomain = "mx.jungbl33.com";
    webmailDomain = "mail.jungbl33.com";
    openPublicMailPorts = true;
    exposeBulwarkPublicly = true;
  };

  time.timeZone = "Asia/Seoul";
  users.motd = "Welcome to vega — storage and services, declared, locked, and tracked.";

  system.stateVersion = "26.11";
}
