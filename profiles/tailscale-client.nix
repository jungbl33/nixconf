{ config, lib, ... }:
{
  # Fleet-wide private transport. Device enrollment remains mutable operator
  # state so no reusable Tailscale credential enters the Nix store.
  services.tailscale = {
    enable = true;
    openFirewall = true;
    # Allow optional exit-node use without selecting one for the user.
    useRoutingFeatures = lib.mkDefault "client";
  };

  assertions = [
    {
      assertion = config.networking.firewall.enable;
      message = "The fleet Tailscale client requires the NixOS firewall to remain enabled.";
    }
    {
      assertion = config.services.tailscale.authKeyFile == null;
      message = "Fleet Tailscale enrollment is interactive operator state; an auth key must not be owned by Nix.";
    }
    {
      assertion =
        !(builtins.elem config.services.tailscale.interfaceName config.networking.firewall.trustedInterfaces);
      message = "The Tailscale interface must not bypass the host firewall as a globally trusted interface.";
    }
  ];
}
