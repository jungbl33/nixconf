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
  expectedEnvFileByHost = {
    orion = null;
    neumann = null;
    torvalds = expectedSecretPath;
    turing = null;
  };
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
      expectedT3Port = if name == "orion" then 39773 else 3773;
      expectedEnvFile = expectedEnvFileByHost.${name};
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
          acmeCert == null || (acmeCert.environmentFile or null) != expectedEnvFile
        ) "${name}-acme-environment-file-drifted"
        ++ lib.optional (
          baseUnit == null
          || (expectedEnvFile != null && !(builtins.elem expectedEnvFile (baseUnit.restartTriggers or [ ])))
          || (expectedEnvFile == null && builtins.elem expectedSecretPath (baseUnit.restartTriggers or [ ]))
        ) "${name}-acme-env-restart-trigger-missing"
        ++ lib.optional (
          renewUnit == null || (renewUnit.unitConfig.ConditionPathExists or null) != expectedSecretPath
        ) "${name}-acme-condition-path-drifted"
        ++ lib.optional (!caddy.enable) "${name}-caddy-disabled"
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

  torvaldsKeys =
    (import ../hosts/torvalds/tailscale-agenix-rules.nix)."tailscale-cloudflare-dns.age".publicKeys;
  orionKeys = (import ../hosts/orion/t3/agenix-rules.nix)."login-keyring.age".publicKeys;
  hostKey = builtins.head torvaldsKeys;
  hasRecoveryRejection =
    hostIdentityPath: recipients:
    let
      evaluated =
        (import ../profiles/tailscale-https.nix {
          agenixNixosModule = { };
          inherit hostIdentityPath;
          dnsSecretEnrollment = {
            file = ../hosts/torvalds/tailscale-cloudflare-dns.age;
            inherit recipients;
          };
        })
          {
            config = torvalds.config;
            inherit lib pkgs;
          };
    in
    builtins.any (
      entry:
      !entry.assertion && lib.hasInfix "independent administrator age recovery recipient" entry.message
    ) evaluated.assertions;

  workstationRejects = hasRecoveryRejection "/etc/age/host.key";

  torvaldsSecret = torvalds.config.age.secrets.tailscale-cloudflare-dns or null;

  failures =
    lib.concatMap (entry: entry.failures) hostChecks
    ++ lib.optional (!openFirewallRejected) "torvalds-open-firewall-assertion-did-not-fire"
    ++ lib.optional (!(workstationRejects [ hostKey ])) "accepted-host-without-recovery"
    ++ lib.optional (
      !(workstationRejects [
        hostKey
        hostKey
      ])
    ) "accepted-duplicate-recovery"
    ++ lib.optional (
      !(workstationRejects [
        hostKey
        "age1bad"
      ])
    ) "accepted-short-recovery"
    ++ lib.optional (
      !(workstationRejects [
        hostKey
        ("age1" + lib.concatStrings (lib.replicate 58 "b"))
      ])
    ) "accepted-invalid-alphabet"
    ++ lib.optional (!(workstationRejects orionKeys)) "accepted-ssh-host-for-native-age"
    ++ lib.optional (!(hasRecoveryRejection null torvaldsKeys)) "accepted-recovery-without-ssh-host"
    ++ lib.optional (hasRecoveryRejection null orionKeys) "rejected-ssh-host-with-recovery"
    ++ lib.optional (workstationRejects torvaldsKeys) "rejected-native-host-with-recovery"
    ++ lib.optional (!torvalds.config.age.enable) "torvalds-agenix-disabled"
    ++ lib.optional (
      torvaldsSecret == null || (torvaldsSecret.mode or null) != "0400"
    ) "torvalds-tailscale-secret-missing-or-permissive";
in
{
  tailscale-https-contract =
    if failures != [ ] then
      throw "Tailscale HTTPS contract failed: ${lib.concatStringsSep ", " failures}"
    else
      pkgs.runCommand "tailscale-https-contract" { } ''
        # age also checks the Bech32 checksum and SSH key encoding.
        for recipient in ${lib.escapeShellArgs (lib.unique (torvaldsKeys ++ orionKeys))}; do
          ${lib.getExe pkgs.age} -r "$recipient" </dev/null >/dev/null
        done
            ${lib.concatMapStringsSep "\n" (entry: ''
              ${lib.getExe pkgs.python3} - \
                ${lib.escapeShellArg entry.name} \
                ${lib.escapeShellArg "${entry.caddy.configFile}"} \
                ${lib.escapeShellArg entry.domain} \
                ${lib.escapeShellArg "http://127.0.0.1:${toString entry.expectedT3Port}"} <<'PY'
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
                          if depth == 1 and stripped:
                              line = stripped.rstrip("{").strip() if opens > closes else stripped
                              if line:
                                  current_lines.append(line)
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

              assert t3_host in blocks, f"{host_name}: missing Caddy site block for {t3_host}"
              assert expected_tls in blocks[t3_host], (
                  f"{host_name}: site block {t3_host} missing ACME TLS directive: {expected_tls}"
              )
              assert expected_proxy in blocks[t3_host], (
                  f"{host_name}: site block {t3_host} missing T3 proxy directive: {expected_proxy}"
              )
              PY
            '') hostChecks}
        ${
          let
            ageKeyPkg = lib.findFirst (
              p: (lib.getName p) == "host-setup-age-key"
            ) (throw "torvalds-host-setup-age-key-missing") torvalds.config.environment.systemPackages;
          in
          ''
            for bad_args in "--status --public-key" "--public-key --status" "--bogus-flag"; do
              rc=0
              # shellcheck disable=SC2086
              ${lib.escapeShellArg (lib.getExe ageKeyPkg)} $bad_args >/dev/null 2>&1 || rc=$?
              if [ "$rc" -ne 2 ]; then
                echo "host-setup-age-key $bad_args: expected exit 2, got $rc" >&2
                exit 1
              fi
            done

            # Exercise host-setup-age-key lifecycle against isolated paths and a sudo stub.
            age_work="$PWD/age-key-test"
            mkdir -p "$age_work/stubs"
            cat > "$age_work/stubs/sudo" <<'SH'
            #!${pkgs.runtimeShell}
            if [ "''${AGE_TEST_SUDO_FAIL:-0}" = "1" ]; then
              echo "sudo: a password is required" >&2
              exit 1
            fi
            exec "$@"
            SH
            cat > "$age_work/stubs/install" <<'SH'
            #!${pkgs.runtimeShell}
            # Strip root ownership flags so install succeeds under the unprivileged sandbox UID.
            args=()
            while [ "$#" -gt 0 ]; do
              case "$1" in
                -o|-g) shift 2 ;;
                *) args+=("$1"); shift ;;
              esac
            done
            exec ${pkgs.coreutils}/bin/install "''${args[@]}"
            SH
            chmod +x "$age_work/stubs/sudo" "$age_work/stubs/install"
            ${lib.getExe pkgs.python3} - \
              ${lib.escapeShellArg (lib.getExe ageKeyPkg)} \
              "$age_work/stubs" \
              "$age_work/etc-age" \
              "$age_work/host-setup-age-key" <<'PY'
            import os
            import re
            import shlex
            import sys
            from pathlib import Path

            src, stubs, key_dir, out = sys.argv[1:]
            text = Path(src).read_text(encoding="utf-8")
            text, n1 = re.subn(
                r"^(?:export )?KEY_PATH=.*$",
                f"export KEY_PATH={shlex.quote(f'{key_dir}/host.key')}",
                text,
                flags=re.M,
            )
            text, n2 = re.subn(
                r"^(?:export )?KEY_DIR=.*$",
                f"export KEY_DIR={shlex.quote(key_dir)}",
                text,
                flags=re.M,
            )
            assert n1 == 1 and n2 == 1, (n1, n2)
            assert 'export PATH="' in text, f"missing export PATH prefix in {src}"
            text = text.replace('export PATH="', f'export PATH="{stubs}:', 1)
            Path(out).write_text(text, encoding="utf-8")
            os.chmod(out, 0o700)
            PY

            # 1. sudo failure must not be misreported as missing or corrupt key.
            if AGE_TEST_SUDO_FAIL=1 "$age_work/host-setup-age-key" --status > "$age_work/sudo-fail.log" 2>&1; then
              echo "host-setup-age-key --status succeeded despite sudo failure" >&2
              exit 1
            fi
            ${pkgs.gnugrep}/bin/grep -Fq "sudo cancelled or unavailable" "$age_work/sudo-fail.log"
            if AGE_TEST_SUDO_FAIL=1 "$age_work/host-setup-age-key" --public-key > "$age_work/sudo-fail-pub.log" 2>&1; then
              echo "host-setup-age-key --public-key succeeded despite sudo failure" >&2
              exit 1
            fi
            ${pkgs.gnugrep}/bin/grep -Fq "sudo cancelled or unavailable" "$age_work/sudo-fail-pub.log"

            # 2. Missing key fails --status and --public-key; setup creates 0400 age1... key.
            if "$age_work/host-setup-age-key" --status >/dev/null 2>&1; then
              echo "host-setup-age-key --status succeeded for missing key" >&2
              exit 1
            fi
            "$age_work/host-setup-age-key" >/dev/null
            test "$(stat -c '%a' "$age_work/etc-age/host.key")" = "400"
            pub1="$("$age_work/host-setup-age-key" --public-key)"
            case "$pub1" in age1*) ;; *) echo "invalid generated public key: $pub1" >&2; exit 1 ;; esac
            "$age_work/host-setup-age-key" --status >/dev/null

            # 3. Re-running setup preserves the existing key.
            "$age_work/host-setup-age-key" >/dev/null
            test "$("$age_work/host-setup-age-key" --public-key)" = "$pub1"

            # 4. A 0-byte leftover regular file is recovered cleanly instead of wedging mv -n.
            chmod 0600 "$age_work/etc-age/host.key"
            : > "$age_work/etc-age/host.key"
            cat > "$age_work/stubs/age-keygen" <<'SH'
            #!${pkgs.runtimeShell}
            if [ "$#" -eq 0 ]; then
              echo generated >> "$AGE_TEST_GENERATIONS"
              sleep 0.2
            fi
            exec ${pkgs.age}/bin/age-keygen "$@"
            SH
            chmod +x "$age_work/stubs/age-keygen"
            export AGE_TEST_GENERATIONS="$age_work/generations"
            pids=()
            for n in 1 2 3 4; do
              "$age_work/host-setup-age-key" > "$age_work/recovered-$n" &
              pids+=("$!")
            done
            for pid in "''${pids[@]}"; do wait "$pid"; done
            pub2="$("$age_work/host-setup-age-key" --public-key)"
            case "$pub2" in age1*) ;; *) echo "failed to recover 0-byte key: $pub2" >&2; exit 1 ;; esac
            test "$pub2" != "$pub1"
            test "$(wc -l < "$AGE_TEST_GENERATIONS")" -eq 1
            for n in 1 2 3 4; do
              grep -Fxq "Public key: $pub2" "$age_work/recovered-$n"
            done

            # 5. Corrupt non-empty key reports corrupt in --status and --public-key.
            chmod 0600 "$age_work/etc-age/host.key"
            printf 'not-an-age-secret-key\n' > "$age_work/etc-age/host.key"
            if "$age_work/host-setup-age-key" --status > "$age_work/corrupt-status.log" 2>&1; then
              echo "host-setup-age-key --status accepted corrupt key" >&2
              exit 1
            fi
            ${pkgs.gnugrep}/bin/grep -Fq "corrupt" "$age_work/corrupt-status.log"
            if "$age_work/host-setup-age-key" --public-key > "$age_work/corrupt-pub.log" 2>&1; then
              echo "host-setup-age-key --public-key accepted corrupt key" >&2
              exit 1
            fi
            ${pkgs.gnugrep}/bin/grep -Fq "corrupt" "$age_work/corrupt-pub.log"

            # 6. Symlink at KEY_PATH is rejected in setup, --status, and --public-key.
            rm -f "$age_work/etc-age/host.key"
            ln -s /dev/null "$age_work/etc-age/host.key"
            if "$age_work/host-setup-age-key" >/dev/null 2>&1; then
              echo "host-setup-age-key accepted symlink KEY_PATH" >&2
              exit 1
            fi
            if "$age_work/host-setup-age-key" --status >/dev/null 2>&1; then
              echo "host-setup-age-key --status accepted symlink KEY_PATH" >&2
              exit 1
            fi
            if "$age_work/host-setup-age-key" --public-key > "$age_work/symlink-pub.log" 2>&1; then
              echo "host-setup-age-key --public-key accepted symlink KEY_PATH" >&2
              exit 1
            fi
            ${pkgs.gnugrep}/bin/grep -Fq "expected regular file" "$age_work/symlink-pub.log"
            if ${pkgs.gnugrep}/bin/grep -Fq "run 'host-setup-age-key' first" "$age_work/symlink-pub.log"; then
              echo "host-setup-age-key --public-key suggested running setup for symlink KEY_PATH" >&2
              exit 1
            fi

            # A symlinked parent must not redirect install, chmod, or public-key derivation.
            mv "$age_work/etc-age" "$age_work/original"
            mkdir -m 0755 "$age_work/redirect"
            ${pkgs.age}/bin/age-keygen > "$age_work/redirect/host.key" 2>/dev/null
            chmod 0644 "$age_work/redirect/host.key"
            ln -s "$age_work/redirect" "$age_work/etc-age"
            for mode in setup --status --public-key; do
              if "$age_work/host-setup-age-key" ''${mode#setup} > "$age_work/dir-$mode.log" 2>&1; then
                echo "accepted symlinked key directory in $mode" >&2
                exit 1
              fi
            done
            ${pkgs.gnugrep}/bin/grep -Fq "expected regular identity directory" "$age_work/dir---public-key.log"
            if ${pkgs.gnugrep}/bin/grep -Fq "run 'host-setup-age-key' first" "$age_work/dir---public-key.log"; then
              echo "host-setup-age-key --public-key suggested running setup for symlink KEY_DIR" >&2
              exit 1
            fi
            test "$(stat -c '%a' "$age_work/redirect")" = 755
            test "$(stat -c '%a' "$age_work/redirect/host.key")" = 644
          ''
        }
        touch "$out"
      '';
}
