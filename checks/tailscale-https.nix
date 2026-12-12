{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  hosts = {
    inherit
      neumann
      orion
      torvalds
      turing
      ;
  };
  expectedSecretPath = "/run/agenix/tailscale-cloudflare-dns";
  portAllowedInScope =
    port: scope:
    builtins.elem port (scope.allowedTCPPorts or [ ])
    || builtins.any (range: range.from <= port && port <= range.to) (scope.allowedTCPPortRanges or [ ]);

  hostChecks = lib.mapAttrsToList (
    name: host:
    let
      domain = "${name}.tailscale.jungbl33.com";
      cfg = host.config;
      tailscaleInterface = cfg.services.tailscale.interfaceName;
      acmeCert = cfg.security.acme.certs.${domain} or null;
      baseUnit = cfg.systemd.services."acme-${domain}" or null;
      renewUnit = cfg.systemd.services."acme-order-renew-${domain}" or null;
      caddy = cfg.services.caddy;
      caddyVhost = caddy.virtualHosts.${domain} or null;
      expectedT3Port = if name == "orion" then 39773 else null;
      caddyT3Vhost = caddy.virtualHosts."t3.${domain}" or null;
      firewallInterfaces = cfg.networking.firewall.interfaces;
      tailscaleFirewall = firewallInterfaces.${tailscaleInterface} or { };
      nonTailscaleFirewallScopes = [
        cfg.networking.firewall
      ]
      ++ builtins.attrValues (builtins.removeAttrs firewallInterfaces [ tailscaleInterface ]);
      allFirewallScopes = [
        cfg.networking.firewall
      ]
      ++ builtins.attrValues firewallInterfaces;
      hasAgePackage = builtins.any (p: (p.pname or null) == "age") cfg.environment.systemPackages;
      hasHostSetupAgeKey = builtins.any (
        p: (lib.getName p) == "host-setup-age-key"
      ) cfg.environment.systemPackages;
      hostSetupAgeKeyOk = hasHostSetupAgeKey == (name != "orion");
      identityOk =
        if name == "orion" then
          builtins.elem "/etc/ssh/ssh_host_ed25519_key" cfg.age.identityPaths
        else
          cfg.age.identityPaths == [ "/etc/age/host.key" ];
      failures =
        lib.optional (!hasAgePackage) "${name}-age-package-missing"
        ++ lib.optional (!hostSetupAgeKeyOk) "${name}-host-setup-age-key-scope-mismatch"
        ++ lib.optional (!identityOk) "${name}-age-identity-paths-drifted"
        ++ lib.optional (!cfg.security.acme.acceptTerms) "${name}-acme-terms-not-accepted"
        ++ lib.optional (
          acmeCert == null
          || (acmeCert.dnsProvider or null) != "cloudflare"
          || (acmeCert.dnsResolver or null) != "1.1.1.1:53"
          || (acmeCert.group or null) != caddy.group
        ) "${name}-acme-cert-drifted"
        ++ lib.optional (
          acmeCert == null || !(builtins.elem "*.${domain}" (acmeCert.extraDomainNames or [ ]))
        ) "${name}-acme-wildcard-san-missing"
        ++ lib.optional (
          acmeCert != null
          && (
            baseUnit == null
            || (
              (acmeCert.environmentFile or null) != null
              && !(builtins.elem (toString acmeCert.environmentFile) (baseUnit.restartTriggers or [ ]))
            )
            || (
              (acmeCert.environmentFile or null) == null
              && builtins.elem expectedSecretPath (baseUnit.restartTriggers or [ ])
            )
          )
        ) "${name}-acme-env-restart-trigger-missing"
        ++ lib.optional (
          acmeCert != null
          && (
            if (acmeCert.environmentFile or null) == null || acmeCert.environmentFile == expectedSecretPath then
              renewUnit == null || (renewUnit.unitConfig.ConditionPathExists or null) != expectedSecretPath
            else
              (renewUnit.unitConfig.ConditionPathExists or null) == expectedSecretPath
          )
        ) "${name}-acme-condition-path-drifted"
        ++ lib.optional (!caddy.enable) "${name}-caddy-disabled"
        ++ lib.optional (
          caddyVhost == null || (caddyVhost.useACMEHost or null) != domain
        ) "${name}-caddy-vhost-drifted"
        ++ lib.optional (
          if expectedT3Port != null then
            caddyT3Vhost == null || (caddyT3Vhost.useACMEHost or null) != domain
          else
            caddyT3Vhost != null
        ) "${name}-caddy-t3-vhost-drifted"
        ++ lib.optional (
          !(portAllowedInScope 443 tailscaleFirewall)
        ) "${name}-https-port-closed-on-tailscale"
        ++ lib.optional (lib.any (portAllowedInScope 443) nonTailscaleFirewallScopes) "${name}-https-port-opened-outside-tailscale"
        ++ lib.optional (lib.any (portAllowedInScope 80) allFirewallScopes) "${name}-http-port-opened";
    in
    {
      inherit
        caddy
        domain
        failures
        name
        expectedT3Port
        ;
    }
  ) hosts;

  invalidTorvalds =
    (torvalds.extendModules {
      modules = [
        { services.caddy.openFirewall = lib.mkForce true; }
      ];
    }).config;
  failedTorvaldsMessages = map (entry: entry.message) (
    builtins.filter (entry: !entry.assertion) invalidTorvalds.assertions
  );
  openFirewallRejected = builtins.any (
    message: lib.hasInfix "Tailscale HTTPS must keep services.caddy.openFirewall disabled" message
  ) failedTorvaldsMessages;

  torvaldsHostKey = "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu";
  hasRecoveryRejection =
    recipients:
    let
      extended =
        (torvalds.extendModules {
          modules = [
            (import ../profiles/tailscale-https.nix {
              agenixNixosModule = { };
              hostIdentityPath = "/etc/age/host.key";
              dnsSecretEnrollment = {
                file = ../hosts/torvalds/tailscale-cloudflare-dns.age;
                inherit recipients;
              };
            })
          ];
        }).config;
    in
    builtins.any (
      entry:
      !entry.assertion && lib.hasInfix "independent administrator age recovery recipient" entry.message
    ) extended.assertions;

  singleKeyRejected = hasRecoveryRejection [ torvaldsHostKey ];
  duplicateKeyRejected = hasRecoveryRejection [
    torvaldsHostKey
    torvaldsHostKey
  ];

  torvaldsSecret = torvalds.config.age.secrets.tailscale-cloudflare-dns or null;
  torvaldsAcmeCert = torvalds.config.security.acme.certs."torvalds.tailscale.jungbl33.com" or null;

  failures =
    lib.concatMap (entry: entry.failures) hostChecks
    ++ lib.optional (!openFirewallRejected) "torvalds-open-firewall-assertion-did-not-fire"
    ++ lib.optional (!singleKeyRejected) "torvalds-single-key-recovery-assertion-did-not-fire"
    ++ lib.optional (!duplicateKeyRejected) "torvalds-duplicate-key-recovery-assertion-did-not-fire"
    ++ lib.optional (!torvalds.config.age.enable) "torvalds-agenix-disabled"
    ++ lib.optional (
      torvaldsSecret == null || (torvaldsSecret.mode or null) != "0400"
    ) "torvalds-tailscale-secret-missing-or-permissive"
    ++ lib.optional (
      torvaldsAcmeCert == null || (torvaldsAcmeCert.environmentFile or null) != expectedSecretPath
    ) "torvalds-acme-environment-file-mismatch";
in
{
  tailscale-https-contract = pkgs.runCommand "tailscale-https-contract" { } ''
    ${
      if failures == [ ] then
        ""
      else
        throw "Tailscale HTTPS contract failed: ${lib.concatStringsSep ", " failures}"
    }
    ${lib.concatMapStringsSep "\n" (entry: ''
      ${lib.getExe pkgs.python3} - \
        ${lib.escapeShellArg entry.name} \
        ${lib.escapeShellArg "${entry.caddy.configFile}"} \
        ${lib.escapeShellArg entry.domain} \
        ${
          lib.escapeShellArg (
            if entry.expectedT3Port == null then "" else "http://127.0.0.1:${toString entry.expectedT3Port}"
          )
        } <<'PY'
      import sys
      from pathlib import Path

      host_name, config_path, domain, expected_upstream = sys.argv[1:]
      text = Path(config_path).read_text(encoding="utf-8")

      blocks: dict[str, list[str]] = {}
      current_header: str | None = None
      current_lines: list[str] = []
      depth = 0
      for raw_line in text.splitlines():
          stripped = raw_line.strip()
          if depth == 0:
              if not stripped or stripped.startswith("#"):
                  continue
              assert stripped.endswith("{"), f"{host_name}: unexpected top-level line: {raw_line!r}"
              current_header = stripped[:-1].strip()
              current_lines = []
              depth = 1
          else:
              opens = stripped.count("{")
              closes = stripped.count("}")
              next_depth = depth + opens - closes
              if next_depth == 0:
                  assert current_header is not None
                  assert current_header not in blocks, f"{host_name}: duplicate Caddy block {current_header!r}"
                  blocks[current_header] = current_lines
                  current_header = None
                  current_lines = []
                  depth = 0
              else:
                  if depth == 1 and opens == 0 and closes == 0 and stripped:
                      current_lines.append(stripped)
                  depth = next_depth
      assert depth == 0, f"{host_name}: unclosed Caddyfile block"

      global_lines = blocks.get("", [])
      assert global_lines.count("auto_https disable_redirects") == 1, (
          f"{host_name}: expected 1 auto_https disable_redirects in global block, got {global_lines!r}"
      )
      assert text.count("auto_https disable_redirects") == 1, (
          f"{host_name}: duplicate auto_https disable_redirects outside global block"
      )

      expected_tls = f"tls /var/lib/acme/{domain}/cert.pem /var/lib/acme/{domain}/key.pem"
      t3_host = f"t3.{domain}"
      expected_proxy = f"reverse_proxy {expected_upstream}"

      assert domain in blocks, f"{host_name}: missing Caddy site block for {domain}"
      assert expected_tls in blocks[domain], (
          f"{host_name}: site block {domain} missing ACME TLS directive: {expected_tls}"
      )

      if expected_upstream:
          assert t3_host in blocks, f"{host_name}: missing Caddy site block for {t3_host}"
          assert expected_tls in blocks[t3_host], (
              f"{host_name}: site block {t3_host} missing ACME TLS directive: {expected_tls}"
          )
          assert expected_proxy in blocks[t3_host], (
              f"{host_name}: site block {t3_host} missing T3 proxy directive: {expected_proxy}"
          )
      else:
          assert t3_host not in blocks, f"{host_name}: unexpected Caddy site block for {t3_host}"
      PY
    '') hostChecks}
    ${
      let
        ageKeyPkg = lib.findFirst (
          p: (lib.getName p) == "host-setup-age-key"
        ) (throw "torvalds-host-setup-age-key-missing") torvalds.config.environment.systemPackages;
      in
      ''
        ${lib.escapeShellArg (lib.getExe ageKeyPkg)} --help >/dev/null
        for bad_args in "--status --public-key" "--public-key --status" "--bogus-flag"; do
          rc=0
          # shellcheck disable=SC2086
          ${lib.escapeShellArg (lib.getExe ageKeyPkg)} $bad_args >/dev/null 2>&1 || rc=$?
          if [ "$rc" -ne 2 ]; then
            echo "host-setup-age-key $bad_args: expected exit 2, got $rc" >&2
            exit 1
          fi
        done
      ''
    }
    touch "$out"
  '';
}
