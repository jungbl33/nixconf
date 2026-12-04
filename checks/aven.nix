{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  workstations = {
    inherit
      neumann
      torvalds
      turing
      ;
  };
  syncDomain = "orion.tailscale.jungbl33.com";
  tailscaleInterface = orion.config.services.tailscale.interfaceName;
  orionAvenPackages = builtins.filter (
    pkg: (pkg.pname or null) == "aven"
  ) orion.config.home-manager.users.jungblee.home.packages;
  workstationAvenPackages = lib.mapAttrs (
    _: host:
    builtins.filter (
      pkg: (pkg.pname or null) == "aven-desktop"
    ) host.config.home-manager.users.jungblee.home.packages
  ) workstations;
  torvaldsAvenOutPath =
    if workstationAvenPackages.torvalds == [ ] then
      null
    else
      (builtins.head workstationAvenPackages.torvalds).outPath;
  serverUnit = orion.config.systemd.services.aven-server or null;
  serverExec = if serverUnit == null then "" else serverUnit.serviceConfig.ExecStart or "";
  expectedDataPath = "/home/jungblee/.local/state/aven/server/sync-server.sqlite";
  dnsSecret = orion.config.age.secrets.aven-cloudflare-dns or null;
  acmeCert = orion.config.security.acme.certs.${syncDomain} or null;
  caddy = orion.config.services.caddy;
  caddyVhost = caddy.virtualHosts.${syncDomain} or null;
  firewallInterfaces = orion.config.networking.firewall.interfaces;
  tailscaleFirewall = firewallInterfaces.${tailscaleInterface} or { };
  nonTailscaleFirewallScopes = [
    orion.config.networking.firewall
  ]
  ++ builtins.attrValues (builtins.removeAttrs firewallInterfaces [ tailscaleInterface ]);
  allFirewallScopes = [
    orion.config.networking.firewall
  ]
  ++ builtins.attrValues firewallInterfaces;
  portAllowedInScope =
    port: scope:
    builtins.elem port (scope.allowedTCPPorts or [ ])
    || builtins.any (range: range.from <= port && port <= range.to) (scope.allowedTCPPortRanges or [ ]);
  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: pkgsFound:
      let
        host = workstations.${name};
        avenBind =
          host.config.home-manager.users.jungblee.wayland.windowManager.niri.settings.binds."Mod+A" or null;
        expectedSpawn = if pkgsFound == [ ] then null else [ (lib.getExe (builtins.head pkgsFound)) ];
      in
      lib.optional (pkgsFound == [ ]) "${name}-aven-desktop-package-missing"
      ++ lib.optional (
        pkgsFound != [ ]
        && torvaldsAvenOutPath != null
        && (builtins.head pkgsFound).outPath != torvaldsAvenOutPath
      ) "${name}-aven-desktop-package-mismatch"
      ++ lib.optional (
        avenBind == null
        || (avenBind._props.repeat or true) != false
        || (avenBind.spawn or null) != expectedSpawn
      ) "${name}-aven-niri-bind-drifted"
    ) workstationAvenPackages
  );
  failures =
    lib.optional (orionAvenPackages == [ ]) "orion-aven-package-missing"
    ++ workstationFailures
    ++ lib.optional (serverUnit == null) "aven-server-unit-missing"
    ++ lib.optional (
      serverUnit != null && (serverUnit.serviceConfig.User or null) != "jungblee"
    ) "aven-server-unexpected-user"
    ++ lib.optional (
      serverUnit != null && (serverUnit.unitConfig.ConditionPathExists or null) != expectedDataPath
    ) "aven-server-condition-missing"
    ++ lib.optional (
      !lib.hasInfix (lib.escapeShellArgs [
        "--bind"
        "127.0.0.1:3746"
      ]) serverExec
    ) "aven-server-not-loopback"
    ++ lib.optional (
      dnsSecret == null || (dnsSecret.mode or null) != "0400"
    ) "aven-cloudflare-secret-missing-or-permissive"
    ++ lib.optional (!orion.config.security.acme.acceptTerms) "aven-acme-terms-not-accepted"
    ++ lib.optional (
      acmeCert == null
      || (acmeCert.dnsProvider or null) != "cloudflare"
      || dnsSecret == null
      || (acmeCert.environmentFile or null) != dnsSecret.path
      || (acmeCert.group or null) != caddy.group
    ) "aven-acme-cert-drifted"
    ++ lib.optional (!caddy.enable) "aven-caddy-disabled"
    ++ lib.optional caddy.openFirewall "aven-caddy-opened-public-firewall"
    ++ lib.optional (
      !lib.hasInfix "auto_https disable_redirects" (caddy.globalConfig or "")
    ) "aven-caddy-http-redirects-not-disabled"
    ++ lib.optional (
      caddyVhost == null
      || (caddyVhost.useACMEHost or null) != syncDomain
      || !lib.hasInfix "reverse_proxy http://127.0.0.1:3746" (caddyVhost.extraConfig or "")
    ) "aven-caddy-vhost-drifted"
    ++ lib.optional (!(portAllowedInScope 443 tailscaleFirewall)) "aven-https-port-closed-on-tailscale"
    ++ lib.optional (lib.any (portAllowedInScope 443) nonTailscaleFirewallScopes) "aven-https-port-opened-outside-tailscale"
    ++ lib.optional (lib.any (portAllowedInScope 80) allFirewallScopes) "aven-http-port-opened"
    ++ lib.optional (lib.any (portAllowedInScope 3746) allFirewallScopes) "aven-port-opened-in-firewall";
in
{
  aven-contract =
    let
      findSetup = builtins.filter (p: (lib.getName p) == "host-setup-aven");
      orionSetupPkgs = findSetup orion.config.environment.systemPackages;
      hmSetupPkgs = host: findSetup (host.config.home-manager.users.jungblee.home.packages or [ ]);
      neumannSetupPkgs = hmSetupPkgs neumann;
      torvaldsSetupPkgs = hmSetupPkgs torvalds;
      turingSetupPkgs = hmSetupPkgs turing;
    in
    assert builtins.length orionSetupPkgs == 1;
    assert builtins.length neumannSetupPkgs == 1;
    assert builtins.length torvaldsSetupPkgs == 1;
    assert builtins.length turingSetupPkgs == 1;
    let
      orionSetupPkg = builtins.head orionSetupPkgs;
      torvaldsSetupPkg = builtins.head torvaldsSetupPkgs;
    in
    assert orionSetupPkg != torvaldsSetupPkg;
    pkgs.runCommand "aven-contract" { } ''
      ${
        if failures == [ ] then "" else throw "Aven contract failed: ${lib.concatStringsSep ", " failures}"
      }
      expect_exit() {
        local expected="$1" label="$2"
        shift 2
        local actual=0
        "$@" >/dev/null 2>&1 || actual=$?
        if [ "$actual" -ne "$expected" ]; then
          echo "$label: expected exit $expected, got $actual" >&2
          exit 1
        fi
      }
      ${lib.escapeShellArg (lib.getExe orionSetupPkg)} --help >/dev/null
      ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --help >/dev/null
      expect_exit 2 "orion: host-setup-aven --status --force" \
        ${lib.escapeShellArg (lib.getExe orionSetupPkg)} --status --force
      expect_exit 2 "torvalds: host-setup-aven --status --invite" \
        ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --status --invite
      expect_exit 2 "torvalds: host-setup-aven --force --status" \
        ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --force --status
      expect_exit 2 "torvalds: host-setup-aven --force --daemon-only" \
        ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --force --daemon-only
      touch "$out"
    '';
}
