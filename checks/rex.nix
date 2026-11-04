{
  lib,
  orion,
  pkgs,
}:
let
  rexPort = 7297;
  firewallScopes = [
    orion.config.networking.firewall
  ]
  ++ builtins.attrValues orion.config.networking.firewall.interfaces;
  portAllowedInScope =
    port: scope:
    builtins.elem port (scope.allowedTCPPorts or [ ])
    || builtins.any (range: range.from <= port && port <= range.to) (scope.allowedTCPPortRanges or [ ]);
  expectedPrincipal = "tailscale:dlwjdqls0828@gmail.com";
  accountsText = orion.config.environment.etc."rex/accounts.jsonc".text or null;
  accountsConfig = if accountsText == null then null else builtins.fromJSON accountsText;
  loginUnit = orion.config.systemd.services."rex-login-server" or null;
  loginExec = if loginUnit == null then "" else (loginUnit.serviceConfig.ExecStart or "");
  serveUnit = orion.config.systemd.services."rex-tailscale-serve" or null;
  serveExec = if serveUnit == null then "" else (serveUnit.serviceConfig.ExecStart or "");
  failures =
    lib.optional (accountsConfig == null) "rex-accounts-file-missing"
    ++ lib.optional (
      accountsConfig != null && builtins.attrNames (accountsConfig.accounts or { }) != [ "jungblee" ]
    ) "rex-unexpected-account-grant"
    ++ lib.optional (
      accountsConfig != null
      && (accountsConfig.accounts.jungblee.principals or [ ]) != [ expectedPrincipal ]
    ) "rex-owner-principal-drifted"
    ++ lib.optional (
      accountsConfig != null
      &&
        (accountsConfig.defaults or { }) != {
          ${expectedPrincipal} = "jungblee";
        }
    ) "rex-default-principal-mapping-drifted"
    ++ lib.optional (loginUnit == null || loginExec == "") "rex-login-server-unit-missing"
    ++ lib.optional (
      serveUnit == null || !(lib.hasInfix "--https=${toString rexPort}" serveExec)
    ) "rex-tailscale-serve-unit-drifted"
    ++ lib.optional (lib.any (portAllowedInScope rexPort) firewallScopes) "rex-port-opened-in-firewall";
in
{
  rex-contract =
    if failures != [ ] then
      throw "Orion Rex contract failed: ${lib.concatStringsSep ", " failures}"
    else
      pkgs.runCommand "rex-contract" { } ''
        touch "$out"
      '';
}
