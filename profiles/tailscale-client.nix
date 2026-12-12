{
  config,
  lib,
  pkgs,
  ...
}:
let
  advertisesExitNode = lib.elem "--advertise-exit-node" config.services.tailscale.extraSetFlags;
  routingMode = config.services.tailscale.useRoutingFeatures;
  hostSetupTailscale = pkgs.writeShellApplication {
    name = "host-setup-tailscale";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.tailscale
    ];
    runtimeEnv = {
      ROUTING_MODE = routingMode;
      ADVERTISES_EXIT_NODE = if advertisesExitNode then "true" else "false";
      TAILSCALE_SET_FLAGS_FILE = pkgs.writeText "tailscale-set-flags.json" (
        builtins.toJSON config.services.tailscale.extraSetFlags
      );
    };
    text = builtins.readFile ./host-setup-tailscale.sh;
  };
in
{
  # Fleet-wide private transport. Device enrollment remains mutable operator
  # state so no reusable Tailscale credential enters the Nix store.
  environment.systemPackages = [ hostSetupTailscale ];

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
    {
      assertion = config.services.tailscale.extraUpFlags == [ ];
      message = "Fleet Tailscale client must use extraSetFlags rather than extraUpFlags so host-setup-tailscale stays aligned with declarative settings.";
    }
  ];
}
