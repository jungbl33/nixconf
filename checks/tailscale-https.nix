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
    orion = expectedSecretPath;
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
      tailscaleAuth = cfg.services.tailscaleAuth;
      hasStudyBoard = name == "orion";
      caddyUnit = cfg.systemd.services.caddy or { };
      caddyExtraGroups = cfg.users.users.caddy.extraGroups or [ ];
      caddySupGroups = caddyUnit.serviceConfig.SupplementaryGroups or [ ];
      authUnit = cfg.systemd.services.tailscale-nginx-auth or { };
      studyBoardUnit =
        if (cfg ? hjem) && (cfg.hjem.users ? jungblee) then
          cfg.hjem.users.jungblee.systemd.services.study-board or null
        else
          cfg.home-manager.users.jungblee.systemd.user.services.study-board or null;
      studyBoardEnvFile =
        if studyBoardUnit == null then
          null
        else
          studyBoardUnit.serviceConfig.EnvironmentFile or studyBoardUnit.Service.EnvironmentFile or null;
      expectedRootUpstreams = lib.optional (name == "orion") "127.0.0.1:3746";
      expectedT3Port = if name == "orion" then 39773 else 3773;
      expectedBoardUpstream = if hasStudyBoard then "127.0.0.1:7310" else "";
      expectedBoardAuthSocket = if hasStudyBoard then "unix/${tailscaleAuth.socketPath}" else "";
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
        ++ lib.optional (lib.any (portAllowedInScope 80) allFirewallScopes) "${name}-http-port-opened"
        ++ lib.optionals hasStudyBoard (
          lib.optional (!tailscaleAuth.enable) "${name}-tailscale-auth-disabled"
          ++ lib.optional (
            !(builtins.elem tailscaleAuth.group caddyExtraGroups)
            || !(builtins.elem tailscaleAuth.group caddySupGroups)
          ) "${name}-caddy-missing-tailscale-auth-group"
          ++ lib.optional (
            !(builtins.elem "tailscale-nginx-auth.socket" (caddyUnit.wants or [ ]))
            || !(builtins.elem "tailscale-nginx-auth.socket" (caddyUnit.after or [ ]))
          ) "${name}-caddy-missing-tailscale-auth-socket-order"
          ++ lib.optional (
            !(builtins.elem "tailscaled.service" (authUnit.partOf or [ ]))
          ) "${name}-tailscale-auth-missing-tailscaled-partof"
          ++ lib.optional (
            cfg.systemd.services ? study-board-tailscale-serve
          ) "${name}-legacy-study-board-tailscale-serve-still-enabled"
          ++ lib.optional (
            studyBoardEnvFile != "/home/jungblee/Projects/study/board/board.env"
          ) "${name}-study-board-env-file-drifted"
        );
    in
    {
      inherit
        caddy
        domain
        failures
        expectedRootUpstreams
        expectedT3Port
        expectedBoardUpstream
        expectedBoardAuthSocket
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

  recoveryKey = import ../profiles/recovery-key.nix;
  torvaldsKeys =
    (import ../hosts/torvalds/tailscale-agenix-rules.nix)."tailscale-cloudflare-dns.age".publicKeys;
  orionKeys =
    (import ../hosts/orion/tailscale-agenix-rules.nix)."tailscale-cloudflare-dns.age".publicKeys;
  hostKey = builtins.head torvaldsKeys;
  otherClassicAgeKey = "age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p";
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
  orionSecret = orion.config.age.secrets.tailscale-cloudflare-dns or null;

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
        (builtins.substring 0 61 (builtins.elemAt torvaldsKeys 1))
      ])
    ) "accepted-short-recovery"
    ++ lib.optional (
      !(workstationRejects [
        hostKey
        ("age1" + lib.concatStrings (lib.replicate 58 "b"))
      ])
    ) "accepted-invalid-alphabet"
    ++ lib.optional (
      !(workstationRejects [
        hostKey
        otherClassicAgeKey
      ])
    ) "accepted-wrong-recovery-recipient"
    ++ lib.optional (!(workstationRejects orionKeys)) "accepted-ssh-host-for-native-age"
    ++ lib.optional (!(hasRecoveryRejection null torvaldsKeys)) "accepted-recovery-without-ssh-host"
    ++ lib.optional (hasRecoveryRejection null orionKeys) "rejected-ssh-host-with-recovery"
    ++ lib.optional (workstationRejects torvaldsKeys) "rejected-native-host-with-recovery"
    ++ lib.optional (!torvalds.config.age.enable) "torvalds-agenix-disabled"
    ++ lib.optional (
      torvaldsSecret == null || (torvaldsSecret.mode or null) != "0400"
    ) "torvalds-tailscale-secret-missing-or-permissive"
    ++ lib.optional (!orion.config.age.enable) "orion-agenix-disabled"
    ++ lib.optional (
      orionSecret == null || (orionSecret.mode or null) != "0400"
    ) "orion-tailscale-secret-missing-or-permissive";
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

        check_caddy() {
          echo "Checking HTTPS routes for $1"
          ${lib.getExe pkgs.caddy} adapt --adapter caddyfile --config "$2" > caddy.json
          ${lib.getExe pkgs.jq} -e \
            --arg domain "$1" \
            --arg upstream "$3" \
            --argjson rootUpstreams "$4" \
            --arg boardUpstream "$5" \
            --arg boardAuthSocket "$6" '
            def handlers: .. | objects | select(has("handler"));
            def unconditional_handlers:
              [
                (.handle // [])[]
                | if .handler == "subroute" then
                    (.routes // [])[]
                    | select((.match // []) == [])
                    | unconditional_handlers[]
                  else
                    .
                  end
              ];
            def first_terminal:
              [unconditional_handlers[] | select(.handler == "static_response" or .handler == "reverse_proxy")][0];
            def upstreams:
              handlers | select(.handler == "reverse_proxy")
              | if .dynamic_upstreams or .transport.tls
                then error("expected a static HTTP upstream")
                else .upstreams[].dial end;
            def sites:
              [.routes[] | {match, upstreams: [upstreams]}] | sort_by(.match);
            def site_route($host):
              .routes[] | select(.match == [{host: [$host]}]);
            def root_ok($domain; $rootUpstreams):
              (site_route($domain) | first_terminal) as $h
              | if ($rootUpstreams | length) == 0 then
                  $h != null and $h.handler == "static_response" and (($h.status_code // 200 | tonumber) == 200)
                else
                  $h != null and $h.handler == "reverse_proxy" and ([$h | upstreams] == $rootUpstreams)
                end;
            def t3_ok($t3; $upstream):
              (site_route($t3) | first_terminal) as $h
              | $h != null
                and $h.handler == "reverse_proxy"
                and ([$h | upstreams] == [$upstream]);
            def board_ok($board; $authSock; $upstream):
              if $upstream == "" then
                true
              else
                [site_route($board) | unconditional_handlers[] | select(.handler == "reverse_proxy")] as $proxies
                | ($proxies | length) == 2
                and ([$proxies[0] | upstreams] == [$authSock])
                and ($proxies[0].rewrite == {method: "GET", uri: "/auth"})
                and ($proxies[0].headers.request.set."Remote-Addr" == ["{http.request.remote.host}"])
                and ($proxies[0].headers.request.set."Remote-Port" == ["{http.request.remote.port}"])
                and (any(($proxies[0].handle_response // [])[];
                  .match.status_code == [2]
                  and ([.routes[].handle[] | select(.handler == "headers") | .request] as $hdrs
                    | ($hdrs | length) == 2
                    and ($hdrs[0].delete == ["Tailscale-User-Login"])
                    and ($hdrs[1].set."Tailscale-User-Login" == ["{http.reverse_proxy.header.Tailscale-User}"]))
                ))
                and ([$proxies[1] | upstreams] == [$upstream])
              end;

            # Resolve generated certificate tags back to the ACME files.
            def tls_hosts($tags):
              [.tls_connection_policies[] | select(.match.sni?)
                | (.certificate_selection.any_tag // []) as $selected
                | if $selected == [] or ($selected - $tags != [])
                  then error("unexpected TLS certificate for " + (.match.sni | join(", ")))
                  else .match.sni[] end] | sort;

            ("t3." + $domain) as $t3
            | ("board." + $domain) as $board
            | ("/var/lib/acme/" + $domain) as $acme
            | (if $boardUpstream == "" then [$domain, $t3] else [$domain, $t3, $board] end | sort) as $expectedHosts
            | (
                [
                  {match: [{host: [$domain]}], upstreams: $rootUpstreams},
                  {match: [{host: [$t3]}], upstreams: [$upstream]}
                ]
                + (if $boardUpstream == "" then [] else [{match: [{host: [$board]}], upstreams: [$boardAuthSocket, $boardUpstream]}] end)
                | sort_by(.match)
              ) as $expectedSites
            | [.apps.tls.certificates.load_files[]
                | select(.certificate == ($acme + "/cert.pem") and .key == ($acme + "/key.pem"))
                | .tags[]] as $tags
            | .apps.http.servers
            | length > 0 and all(.[];
                .automatic_https.disable_redirects == true
                and (.listen | length > 0 and all(endswith(":443")))
                and all(handlers | select(.handler == "static_response");
                  (.status_code // 200 | tonumber) as $code | $code < 300 or $code >= 400)
                and tls_hosts($tags) == $expectedHosts
                and sites == $expectedSites
                and root_ok($domain; $rootUpstreams)
                and t3_ok($t3; $upstream)
                and board_ok($board; $boardAuthSocket; $boardUpstream)
              )
          ' caddy.json
        }
        ${lib.concatMapStringsSep "\n" (entry: ''
          check_caddy ${
            lib.escapeShellArgs [
              entry.domain
              (toString entry.caddy.configFile)
              "127.0.0.1:${toString entry.expectedT3Port}"
              (builtins.toJSON entry.expectedRootUpstreams)
              entry.expectedBoardUpstream
              entry.expectedBoardAuthSocket
            ]
          }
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
              "$age_work/host-setup-age-key" \
              ${lib.escapeShellArg "${lib.getBin pkgs.coreutils}/bin"} \
              ${lib.escapeShellArg "${lib.getBin pkgs.age}/bin"} <<'PY'
            import os
            import sys
            from pathlib import Path

            src, stubs, key_dir, out, coreutils_bin, age_bin = sys.argv[1:]
            text = Path(src).read_text(encoding="utf-8")
            assert "/etc/age/host.key" in text, f"unexpected packaged KEY_PATH in {src}"
            assert coreutils_bin in text and age_bin in text, f"missing expected store bins in {src}"
            text = (
                text.replace("/etc/age", key_dir)
                .replace(coreutils_bin, f"{stubs}:{coreutils_bin}")
                .replace(age_bin, f"{stubs}:{age_bin}")
            )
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
            if "$age_work/host-setup-age-key" --public-key >/dev/null 2>&1; then
              echo "host-setup-age-key --public-key succeeded for missing key" >&2
              exit 1
            fi
            "$age_work/host-setup-age-key" >/dev/null
            test "$(stat -c '%a' "$age_work/etc-age/host.key")" = "400"
            pub1="$("$age_work/host-setup-age-key" --public-key)"
            printf '%s\n' "$pub1" | ${pkgs.gnugrep}/bin/grep -Eq '^age1[02-9ac-hj-np-z]{58}$'
            ${lib.getExe pkgs.age} -r "$pub1" -r ${lib.escapeShellArg recoveryKey.recipient} </dev/null >/dev/null
            "$age_work/host-setup-age-key" --status >/dev/null

            # 3. Re-running setup preserves the existing key.
            "$age_work/host-setup-age-key" >/dev/null
            test "$("$age_work/host-setup-age-key" --public-key)" = "$pub1"

            # 4. A 0-byte leftover regular file is recovered cleanly instead of wedging mv -n.
            chmod 0600 "$age_work/etc-age/host.key"
            : > "$age_work/etc-age/host.key"
            cat > "$age_work/stubs/age-keygen" <<'SH'
            #!${pkgs.runtimeShell}
            if [ "''${1:-}" != "-y" ]; then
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
            printf '%s\n' "$pub2" | ${pkgs.gnugrep}/bin/grep -Eq '^age1[02-9ac-hj-np-z]{58}$'
            ${lib.getExe pkgs.age} -r "$pub2" -r ${lib.escapeShellArg recoveryKey.recipient} </dev/null >/dev/null
            test "$pub2" != "$pub1"
            test "$(wc -l < "$AGE_TEST_GENERATIONS")" -eq 1
            for n in 1 2 3 4; do
              grep -Fxq "Public key: $pub2" "$age_work/recovered-$n"
            done

            # 4b. An existing post-quantum hybrid key is reported incompatible without overwriting it.
            chmod 0600 "$age_work/etc-age/host.key"
            ${pkgs.age}/bin/age-keygen > "$age_work/etc-age/host.key" 2>/dev/null
            chmod 0400 "$age_work/etc-age/host.key"
            cp "$age_work/etc-age/host.key" "$age_work/pq-orig.key"
            for mode in setup --status --public-key; do
              if "$age_work/host-setup-age-key" ''${mode#setup} > "$age_work/pq-$mode.log" 2>&1; then
                echo "host-setup-age-key accepted incompatible PQ key in $mode" >&2
                exit 1
              fi
              ${pkgs.gnugrep}/bin/grep -Fq "incompatible age recipient" "$age_work/pq-$mode.log"
            done
            cmp -s "$age_work/pq-orig.key" "$age_work/etc-age/host.key"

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

            # 6. Symlink at KEY_PATH targeting a valid age key is rejected without altering target.
            rm -f "$age_work/etc-age/host.key"
            ${pkgs.age}/bin/age-keygen > "$age_work/symlink-target.key" 2>/dev/null
            chmod 0644 "$age_work/symlink-target.key"
            cp "$age_work/symlink-target.key" "$age_work/symlink-target.orig"
            ln -s "$age_work/symlink-target.key" "$age_work/etc-age/host.key"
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
            test "$(stat -c '%a' "$age_work/symlink-target.key")" = 644
            cmp -s "$age_work/symlink-target.orig" "$age_work/symlink-target.key"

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

            # Non-EEXIST ln failure must surface the real ln error rather than blaming target type.
            rm -f "$age_work/etc-age"
            mkdir -m 0700 "$age_work/etc-age"
            cat > "$age_work/stubs/ln" <<'SH'
            #!${pkgs.runtimeShell}
            echo "ln: failed to create hard link: Operation not supported" >&2
            exit 1
            SH
            chmod +x "$age_work/stubs/ln"
            if "$age_work/host-setup-age-key" > "$age_work/ln-fail.log" 2>&1; then
              echo "host-setup-age-key succeeded despite ln failure" >&2
              exit 1
            fi
            ${pkgs.gnugrep}/bin/grep -Fq "Operation not supported" "$age_work/ln-fail.log"
            if ${pkgs.gnugrep}/bin/grep -Fq "not a regular file" "$age_work/ln-fail.log"; then
              echo "host-setup-age-key misreported non-EEXIST ln failure as non-regular target" >&2
              exit 1
            fi
          ''
        }
        touch "$out"
      '';
}
