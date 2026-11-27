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
  expectedPrincipal = "tailscale:dlwjdqls0828@gmail.com";
  accountNames = builtins.attrNames (rexLogin.accounts or { });
  ownerPrincipals = rexLogin.accounts.jungblee.principals or [ ];
  defaultAccountMap = rexLogin.defaults or { };
  failures =
    lib.optional (!rexLogin.enable) "rex-login-server-disabled"
    ++ lib.optional (!rexLogin.tailscaleServe.enable) "rex-tailscale-serve-disabled"
    ++ lib.optional (rexPort != 7297) "rex-https-port-drifted"
    ++ lib.optional (lib.any (portAllowedInScope rexPort) firewallScopes) "rex-port-opened-in-firewall"
    ++ lib.optional (accountNames != [ "jungblee" ]) "rex-unexpected-account-grant"
    ++ lib.optional (ownerPrincipals != [ expectedPrincipal ]) "rex-owner-principal-drifted"
    ++ lib.optional (
      defaultAccountMap != {
        ${expectedPrincipal} = "jungblee";
      }
    ) "rex-default-principal-mapping-drifted"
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
