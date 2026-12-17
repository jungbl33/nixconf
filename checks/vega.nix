{
  lib,
  pkgs,
  vega,
}:
let
  cfg = vega.config;
  wan = cfg.systemd.network.networks."10-wan";
  bootstrapDisk = import ../hosts/vega/bootstrap-disk.nix { inherit pkgs; };
  routeGateways = map (r: {
    inherit (r) Gateway GatewayOnLink;
  }) wan.routes;
in
assert lib.assertMsg (lib.all (
  entry: entry.assertion
) cfg.assertions) "Vega host assertions must all pass.";
assert lib.assertMsg (
  cfg.boot.loader.grub.enable && cfg.boot.loader.grub.device == "/dev/vda"
) "Vega must use BIOS GRUB on /dev/vda.";
assert lib.assertMsg (
  cfg.networking.hostName == "vega" && !cfg.networking.useDHCP && cfg.networking.useNetworkd
) "Vega must use static systemd-networkd networking.";
assert lib.assertMsg (
  wan.matchConfig.MACAddress == "00:5f:c4:f1:4a:51"
) "Vega WAN must match the verified Virtio NIC MAC address.";
assert lib.assertMsg (
  wan.address == [
    "141.98.198.207/24"
    "2403:71c0:2000:147c::a/64"
  ]
) "Vega WAN addresses must match the verified IPv4 and IPv6 allocations.";
assert lib.assertMsg (
  routeGateways == [
    {
      Gateway = "141.98.198.1";
      GatewayOnLink = true;
    }
    {
      Gateway = "2403:71c0:2000::1";
      GatewayOnLink = true;
    }
  ]
) "Vega IPv4 and IPv6 gateways must both set GatewayOnLink.";
assert lib.assertMsg (
  cfg.fileSystems."/".device == "/dev/disk/by-label/vega-root"
  && cfg.fileSystems."/srv".device == "/dev/disk/by-label/vega-data"
  && builtins.elem "nofail" cfg.fileSystems."/srv".options
  && builtins.elem "noatime" cfg.fileSystems."/srv".options
) "Vega filesystems must separate vega-root and nofail vega-data (/srv).";
assert lib.assertMsg (
  cfg.zramSwap.enable && cfg.zramSwap.algorithm == "zstd"
) "Vega must enable zstd zramSwap.";
assert lib.assertMsg (
  cfg.services.openssh.enable
  && cfg.services.openssh.settings.PasswordAuthentication == false
  && cfg.services.openssh.settings.PermitRootLogin == "prohibit-password"
  && cfg.users.users.jungblee.openssh.authorizedKeys.keys != [ ]
) "Vega must enforce key-only SSH with operator authorized key.";
assert lib.assertMsg (
  cfg.services.tailscale.enable
  && cfg.networking.firewall.enable
  && !(builtins.elem cfg.services.tailscale.interfaceName cfg.networking.firewall.trustedInterfaces)
) "Vega must run Tailscale with firewall enabled and tailscale0 untrusted.";
assert lib.assertMsg (
  !(vega.options ? home-manager)
) "Vega Phase 1 must stay decoupled from Home Manager and workstation AI CLIs.";
pkgs.runCommand "vega-contract" { } ''
  test -f ${bootstrapDisk}
  test -x ${bootstrapDisk}
  ${pkgs.bash}/bin/bash -n ${bootstrapDisk}
  touch "$out"
''
