{
  lib,
  orion,
  pkgs,
}:
let
  rexLogin = orion.config.services.rex.loginServer;
  rexPort = rexLogin.tailscaleServe.httpsPort;
  firewallScopes = [
    orion.config.networking.firewall
  ]
  ++ builtins.attrValues orion.config.networking.firewall.interfaces;
  portAllowedInScope =
    port: scope:
    builtins.elem port (scope.allowedTCPPorts or [ ])
    || builtins.any (range: range.from <= port && port <= range.to) (scope.allowedTCPPortRanges or [ ]);
  failures =
    lib.optional (!rexLogin.enable) "rex-login-server-disabled"
    ++ lib.optional (!rexLogin.tailscaleServe.enable) "rex-tailscale-serve-disabled"
    ++ lib.optional (rexPort != 7297) "rex-https-port-drifted"
    ++ lib.optional (lib.any (portAllowedInScope rexPort) firewallScopes) "rex-port-opened-in-firewall"
    ++ lib.optional (
      !(builtins.hasAttr "rex-login-server" orion.config.systemd.services)
    ) "rex-login-server-unit-missing"
    ++ lib.optional (
      !(builtins.hasAttr "rex-tailscale-serve" orion.config.systemd.services)
    ) "rex-tailscale-serve-unit-missing";
in
{
  rex-contract = pkgs.runCommand "rex-contract" { } ''
    ${
      if failures == [ ] then
        ""
      else
        throw "Orion Rex contract failed: ${lib.concatStringsSep ", " failures}"
    }
    touch "$out"
  '';
}
