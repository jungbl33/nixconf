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
  orionAvenPackages = builtins.filter (
    pkg: (pkg.pname or null) == "aven"
  ) orion.config.home-manager.users.jungblee.home.packages;
  orionAvenBin =
    if orionAvenPackages == [ ] then null else lib.getExe (builtins.head orionAvenPackages);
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
  syncUnit = orion.config.systemd.services.aven-sync or { };
  syncSvc = syncUnit.serviceConfig or { };
  syncPreflight = lib.removeSuffix " aven-sync" (syncSvc.ExecCondition or "");
  mcpUnit = orion.config.systemd.services.aven-mcp or null;
  mcpSvc = if mcpUnit == null then { } else mcpUnit.serviceConfig or { };
  mcpExec = mcpSvc.ExecStart or "";
  mcpConditions =
    if mcpUnit == null then [ ] else lib.toList (mcpUnit.unitConfig.ConditionPathExists or [ ]);
  tunnelUnit = orion.config.systemd.services.aven-mcp-tunnel or null;
  tunnelSvc = if tunnelUnit == null then { } else tunnelUnit.serviceConfig or { };
  tunnelExec = tunnelSvc.ExecStart or "";
  tunnelConditions =
    if tunnelUnit == null then [ ] else lib.toList (tunnelUnit.unitConfig.ConditionPathExists or [ ]);
  expectedDataPath = "/home/jungblee/.local/state/aven/server/sync-server.sqlite";
  expectedClientDataPath = "/home/jungblee/.local/state/aven/db.sqlite";
  expectedMcpTokenPath = "/run/agenix/aven-mcp-token";
  expectedTunnelTokenPath = "/run/agenix/aven-mcp-tunnel-token";
  avenRules = import ../hosts/orion/aven-agenix-rules.nix;
  hasRecoveryKey =
    ruleName:
    builtins.hasAttr ruleName avenRules
    && builtins.any (key: builtins.match "^age1[02-9ac-hj-np-z]{58}$" key != null) (
      avenRules.${ruleName}.publicKeys or [ ]
    );
  # These are evaluation-only paths. Neither bearer token belongs in the test.
  tokenFiles = {
    tokenFile = ../hosts/orion/aven-mcp-token.age;
    tunnelTokenFile = ../hosts/orion/aven-mcp-tunnel-token.age;
  };
  fixtureTokenFiles = {
    tokenFile = builtins.toFile "aven-mcp-token.age" "fixture-mcp-token\n";
    tunnelTokenFile = builtins.toFile "aven-mcp-tunnel-token.age" "fixture-mcp-tunnel-token\n";
  };
  rotatedFixtureTokenFiles = {
    tokenFile = builtins.toFile "aven-mcp-token.age" "fixture-mcp-token-rotated\n";
    tunnelTokenFile = builtins.toFile "aven-mcp-tunnel-token.age" "fixture-mcp-tunnel-token-rotated\n";
  };
  evalMcpModule =
    {
      mcpEnrollment ? tokenFiles,
      agenixRules ? avenRules,
      tunnelPath ? expectedTunnelTokenPath,
    }:
    (import ../hosts/orion/aven.nix {
      avenPackage = builtins.head orionAvenPackages;
      inherit mcpEnrollment agenixRules;
    })
      {
        config.age.secrets = {
          aven-mcp-token.path = expectedMcpTokenPath;
          aven-mcp-tunnel-token.path = tunnelPath;
        };
        inherit lib pkgs;
      };
  enrolled = evalMcpModule { };
  enrolledUnits = enrolled.systemd.services;
  enrolledWithFixtures = evalMcpModule { mcpEnrollment = fixtureTokenFiles; };
  enrolledWithRotatedFixtures = evalMcpModule { mcpEnrollment = rotatedFixtureTokenFiles; };
  enrolledPreflight = lib.removeSuffix " aven-mcp" enrolledUnits.aven-mcp.serviceConfig.ExecCondition;
  acceptsEnrollment = args: builtins.all (entry: entry.assertion) (evalMcpModule args).assertions;
  hasStartLimit =
    unit:
    (unit.unitConfig.StartLimitIntervalSec or null) == 60
    && (unit.unitConfig.StartLimitBurst or null) == 5;
  orionT3Unit =
    orion.config.home-manager.users.jungblee.xdg.configFile."systemd/user/t3code.service".source;
  dnsSecret = orion.config.age.secrets.tailscale-cloudflare-dns or null;
  acmeCert = orion.config.security.acme.certs.${syncDomain} or null;
  caddyVhost = orion.config.services.caddy.virtualHosts.${syncDomain} or null;
  allFirewallScopes = [
    orion.config.networking.firewall
  ]
  ++ builtins.attrValues orion.config.networking.firewall.interfaces;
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
        "--data"
        expectedDataPath
      ]) serverExec
    ) "aven-server-bind-or-storage-drifted"
    ++ lib.optional (
      serverUnit != null && !(hasStartLimit serverUnit)
    ) "aven-server-start-limit-drifted"
    ++ lib.optional (
      (syncUnit.wantedBy or [ ]) != [ "multi-user.target" ]
      || (syncUnit.restartIfChanged or null) != true
      || (syncUnit.unitConfig.ConditionPathExists or null) != expectedClientDataPath
      || (syncUnit.unitConfig.RefuseManualStart or null) != false
      || !(hasStartLimit syncUnit)
      || !(builtins.elem "aven-mcp.service" (syncUnit.conflicts or [ ]))
      || !(builtins.elem "aven-mcp.service" (syncUnit.after or [ ]))
      || (syncSvc.User or null) != "jungblee"
      || (
        orionAvenBin != null
        &&
          (syncSvc.ExecStart or "") != lib.escapeShellArgs [
            orionAvenBin
            "--db"
            expectedClientDataPath
            "daemon"
          ]
      )
    ) "aven-sync-foreground-worker-drifted"
    ++ lib.optional (
      syncPreflight == ""
      || (syncSvc.ExecCondition or "") != "${syncPreflight} aven-sync"
      || (mcpSvc.ExecCondition or "") != "${syncPreflight} aven-mcp"
      || syncSvc ? ExecStartPre
      || mcpSvc ? ExecStartPre
      || syncSvc ? RestartPreventExitStatus
      || mcpSvc ? RestartPreventExitStatus
    ) "aven-sync-exec-condition-drifted"
    ++ lib.optional (mcpUnit == null) "aven-mcp-unit-missing"
    ++ lib.optional (mcpUnit != null && (mcpSvc.User or null) != "jungblee") "aven-mcp-unexpected-user"
    ++ lib.optional (
      mcpUnit != null
      && (
        !(builtins.elem expectedMcpTokenPath mcpConditions)
        || !(builtins.elem expectedClientDataPath mcpConditions)
      )
    ) "aven-mcp-conditions-missing"
    ++ lib.optional (
      mcpUnit != null && (mcpSvc.EnvironmentFile or null) != expectedMcpTokenPath
    ) "aven-mcp-envfile-drifted"
    ++ lib.optional (
      !lib.hasInfix (lib.escapeShellArgs [
        "--db"
        expectedClientDataPath
        "mcp"
        "--http"
        "--bind"
        "127.0.0.1:3747"
        "--sync"
      ]) mcpExec
    ) "aven-mcp-not-loopback-http-sync"
    ++ lib.optional (
      mcpUnit != null
      && (
        (mcpUnit.wantedBy or [ ]) != [ ]
        || (mcpUnit.restartIfChanged or null) != false
        || (mcpUnit.unitConfig.RefuseManualStart or null) != true
        || !(hasStartLimit mcpUnit)
      )
    ) "aven-mcp-unenrolled-wanted"
    ++ lib.optional (
      mcpUnit != null && (!(mcpSvc.NoNewPrivileges or false) || !(mcpSvc.RestrictSUIDSGID or false))
    ) "aven-mcp-hardening-drifted"
    ++ lib.optional (tunnelUnit == null) "aven-mcp-tunnel-unit-missing"
    ++ lib.optional (
      tunnelUnit != null
      && !builtins.all (deps: builtins.elem "aven-mcp.service" deps) [
        tunnelUnit.bindsTo
        tunnelUnit.after
        tunnelUnit.partOf
      ]
    ) "aven-mcp-tunnel-lifecycle-drifted"
    ++ lib.optional (
      tunnelUnit != null
      && (
        (tunnelUnit.wantedBy or [ ]) != [ ]
        || (tunnelUnit.restartIfChanged or null) != false
        || (tunnelUnit.unitConfig.RefuseManualStart or null) != true
        || !(hasStartLimit tunnelUnit)
      )
    ) "aven-mcp-tunnel-unenrolled-wanted"
    ++ lib.optional (
      tunnelUnit != null
      && (
        !(builtins.elem expectedTunnelTokenPath tunnelConditions)
        || !(builtins.elem expectedMcpTokenPath tunnelConditions)
        || !(builtins.elem expectedClientDataPath tunnelConditions)
      )
    ) "aven-mcp-tunnel-conditions-missing"
    ++ lib.optional (
      tunnelUnit != null
      && (
        !(tunnelSvc.DynamicUser or false)
        || (tunnelSvc.EnvironmentFile or null) != expectedTunnelTokenPath
        || !(tunnelSvc.NoNewPrivileges or false)
        || !(tunnelSvc.ProtectHome or false)
      )
    ) "aven-mcp-tunnel-hardening-drifted"
    ++ lib.optional (
      !lib.hasInfix (lib.escapeShellArgs [
        "--metrics"
        "127.0.0.1:0"
        "run"
      ]) tunnelExec
      || lib.hasInfix "--token" tunnelExec
    ) "aven-mcp-tunnel-command-drifted"
    ++ lib.optional (
      !(hasRecoveryKey "aven-cloudflare-dns.age")
    ) "aven-cloudflare-dns-rule-missing-recovery"
    ++ lib.optional (!(hasRecoveryKey "aven-mcp-token.age")) "aven-mcp-token-rule-missing-recovery"
    ++ lib.optional (
      !(hasRecoveryKey "aven-mcp-tunnel-token.age")
    ) "aven-mcp-tunnel-token-rule-missing-recovery"
    ++ lib.optional (
      dnsSecret == null || (dnsSecret.mode or null) != "0400"
    ) "aven-cloudflare-secret-missing-or-permissive"
    ++ lib.optional (
      acmeCert == null || dnsSecret == null || (acmeCert.environmentFile or null) != dnsSecret.path
    ) "aven-acme-envfile-drifted"
    ++ lib.optional (
      caddyVhost == null
      || !lib.hasInfix "reverse_proxy http://127.0.0.1:3746" (caddyVhost.extraConfig or "")
    ) "aven-caddy-vhost-drifted"
    ++ lib.optional (lib.any (portAllowedInScope 3746) allFirewallScopes) "aven-port-opened-in-firewall"
    ++ lib.optional (lib.any (portAllowedInScope 3747) allFirewallScopes) "aven-mcp-port-opened-in-firewall"
    ++ lib.optionals (orionAvenPackages != [ ]) (
      let
        acceptsFiles = overrides: acceptsEnrollment { mcpEnrollment = tokenFiles // overrides; };
        acceptsKeys =
          rule: keys:
          acceptsEnrollment {
            agenixRules = avenRules // {
              ${rule}.publicKeys = keys;
            };
          };
        hostKey = builtins.head avenRules."aven-mcp-token.age".publicKeys;
      in
      lib.optional (
        enrolled.age.secrets.aven-mcp-token.mode != "0400"
        || enrolled.age.secrets.aven-mcp-tunnel-token.mode != "0400"
        || enrolled.age.secrets.aven-mcp-token.file != tokenFiles.tokenFile
        || enrolled.age.secrets.aven-mcp-tunnel-token.file != tokenFiles.tunnelTokenFile
      ) "enrolled-aven-mcp-secrets-drifted"
      ++ lib.optional (
        enrolledUnits.aven-sync.wantedBy != [ ]
        || enrolledUnits.aven-sync.restartIfChanged != false
        || enrolledUnits.aven-sync.unitConfig.RefuseManualStart != true
        || enrolledUnits.aven-mcp.wantedBy != [ "multi-user.target" ]
        || enrolledUnits.aven-mcp.restartIfChanged != true
        || enrolledUnits.aven-mcp.unitConfig.RefuseManualStart != false
        || enrolledUnits.aven-mcp-tunnel.wantedBy != [ "multi-user.target" ]
        || enrolledUnits.aven-mcp-tunnel.restartIfChanged != true
        || enrolledUnits.aven-mcp-tunnel.unitConfig.RefuseManualStart != false
        || !(builtins.elem "aven-mcp-tunnel.service" enrolledUnits.aven-mcp.wants)
        || enrolledUnits.aven-sync.serviceConfig.ExecCondition != "${enrolledPreflight} aven-sync"
      ) "enrolled-aven-mcp-handoff-drifted"
      ++ lib.optional (
        let
          mcpTrigger = enrolledWithFixtures.systemd.services.aven-mcp.restartTriggers;
          tunnelTrigger = enrolledWithFixtures.systemd.services.aven-mcp-tunnel.restartTriggers;
          rotatedMcpTrigger = enrolledWithRotatedFixtures.systemd.services.aven-mcp.restartTriggers;
          rotatedTunnelTrigger = enrolledWithRotatedFixtures.systemd.services.aven-mcp-tunnel.restartTriggers;
        in
        mcpTrigger != [ (builtins.hashFile "sha256" fixtureTokenFiles.tokenFile) ]
        || tunnelTrigger != [ (builtins.hashFile "sha256" fixtureTokenFiles.tunnelTokenFile) ]
        || mcpTrigger == rotatedMcpTrigger
        || tunnelTrigger == rotatedTunnelTrigger
        || lib.hasInfix "/nix/store/" (builtins.head mcpTrigger)
        || lib.hasInfix "/nix/store/" (builtins.head tunnelTrigger)
      ) "enrolled-aven-mcp-restart-triggers-drifted"
      ++ lib.optional (!(acceptsEnrollment { })) "rejected-valid-mcp-enrollment"
      ++ lib.optional (acceptsEnrollment { mcpEnrollment = "bad"; }) "accepted-non-attrset-mcp-enrollment"
      ++ lib.optional (acceptsKeys "aven-mcp-token.age" [
        123
        (builtins.elemAt avenRules."aven-mcp-token.age".publicKeys 1)
      ]) "accepted-non-string-host-key"
      ++ lib.optional (acceptsFiles {
        tunnelTokenFile = tokenFiles.tokenFile;
      }) "accepted-duplicate-mcp-files"
      ++ lib.optional (acceptsFiles {
        tokenFile = tokenFiles.tunnelTokenFile;
        tunnelTokenFile = tokenFiles.tokenFile;
      }) "accepted-swapped-mcp-files"
      ++ lib.optional (acceptsFiles {
        tokenFile = ../hosts/orion/aven-cloudflare-dns.age;
      }) "accepted-dns-as-mcp"
      ++ lib.optional (acceptsFiles {
        tunnelTokenFile = ../hosts/orion/aven-cloudflare-dns.age;
      }) "accepted-dns-as-tunnel"
      ++ lib.optional (acceptsEnrollment {
        tunnelPath = expectedMcpTokenPath;
      }) "accepted-duplicate-runtime-secret"
      ++
        lib.concatMap
          (
            rule:
            lib.optional (acceptsKeys rule [ hostKey ]) "${rule}-accepted-missing-recovery"
            ++ lib.optional (acceptsKeys rule [
              hostKey
              "age1bad"
            ]) "${rule}-accepted-short-recovery"
            ++ lib.optional (acceptsKeys rule [
              hostKey
              ("age1" + lib.concatStrings (lib.replicate 58 "b"))
            ]) "${rule}-accepted-invalid-alphabet"
          )
          [
            "aven-mcp-token.age"
            "aven-mcp-tunnel-token.age"
          ]
    );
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
      enrolledSetupPkg = builtins.head enrolled.environment.systemPackages;
      daemonProgram = "${torvalds.config.home-manager.users.jungblee.home.profileDirectory}/bin/aven";
    in
    assert orionSetupPkg != torvaldsSetupPkg;
    if failures != [ ] then
      throw "Aven contract failed: ${lib.concatStringsSep ", " failures}"
    else
      pkgs.runCommand "aven-contract" { } ''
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
          expect_exit 2 "orion: host-setup-aven --status --force" \
            ${lib.escapeShellArg (lib.getExe orionSetupPkg)} --status --force
          expect_exit 2 "orion: host-setup-aven --status --join" \
            ${lib.escapeShellArg (lib.getExe orionSetupPkg)} --status --join
          expect_exit 2 "orion: host-setup-aven --join --force" \
            ${lib.escapeShellArg (lib.getExe orionSetupPkg)} --join --force
          expect_exit 2 "torvalds: host-setup-aven --status --invite" \
            ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --status --invite
          expect_exit 2 "torvalds: host-setup-aven --status --join" \
            ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --status --join
          expect_exit 2 "torvalds: host-setup-aven --join --invite" \
            ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --join --invite
          expect_exit 2 "torvalds: host-setup-aven --join --daemon-only" \
            ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --join --daemon-only
          expect_exit 2 "torvalds: host-setup-aven --force --status" \
            ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --force --status
          expect_exit 2 "torvalds: host-setup-aven --force --join" \
            ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --force --join
          expect_exit 2 "torvalds: host-setup-aven --force --daemon-only" \
            ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --force --daemon-only

        # Verify Orion's T3 runner exposes the pinned aven binary on its runtime PATH.
        t3_runner="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' ${lib.escapeShellArg (toString orionT3Unit)})"
        t3_wait_bin="$(${lib.getExe' pkgs.coreutils "realpath"} ${lib.escapeShellArg "${orion.config.system.build.t3OrionSession}/wait-for-keyring/bin/t3-orion-wait-for-keyring"})"
        ${lib.getExe orion.pkgs.python3} - \
          "$t3_runner" \
          "$t3_wait_bin" \
          ${lib.escapeShellArg (lib.getExe' orion.config.system.build.t3OrionSessionDesktop "t3code-desktop")} \
          ${lib.escapeShellArg orionAvenBin} \
          ${lib.escapeShellArg pkgs.runtimeShell} \
          ${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} <<'PY'
        import json
        import os
        import shutil
        import subprocess
        import sys
        import tempfile
        from pathlib import Path

        runner_src, old_wait, old_desktop, expected_aven, runtime_shell, python_exe = sys.argv[1:]
        runner_text = Path(runner_src).read_text(encoding="utf-8")
        assert old_wait in runner_text and old_desktop in runner_text, "runner binary paths drifted"

        with tempfile.TemporaryDirectory(prefix="aven-t3-runner-test-") as tmp:
            root = Path(tmp)
            stub_wait = root / "wait-for-keyring"
            stub_desktop = root / "t3code-desktop"
            harness = root / "t3-orion"
            capture_path = root / "capture.json"

            stub_wait.write_text(f"#!{runtime_shell}\nexit 0\n", encoding="utf-8")
            stub_desktop.write_text(
                f"#!{python_exe}\n"
                "import json, os\n"
                "from pathlib import Path\n"
                "Path(os.environ['AVEN_T3_CAPTURE']).write_text("
                "json.dumps({'PATH': os.environ.get('PATH') or \"\"}), encoding='utf-8')\n",
                encoding="utf-8",
            )
            harness.write_text(
                runner_text.replace(old_wait, str(stub_wait)).replace(old_desktop, str(stub_desktop)),
                encoding="utf-8",
            )
            for p in (stub_wait, stub_desktop, harness):
                os.chmod(p, 0o700)

            env = os.environ.copy()
            env["AVEN_T3_CAPTURE"] = str(capture_path)
            subprocess.run([str(harness)], check=True, env=env)
            captured_path = json.loads(capture_path.read_text(encoding="utf-8"))["PATH"]
            resolved = shutil.which("aven", path=captured_path)
            assert resolved == expected_aven, (
                f"Orion t3-orion runner PATH resolved aven to {resolved!r}, expected {expected_aven!r}"
            )
        PY

        # In addition to the module's format check, verify the actual keys' checksums.
        for recipient in ${
          lib.escapeShellArgs (
            lib.unique (lib.concatMap (rule: rule.publicKeys) (builtins.attrValues avenRules))
          )
        }; do
          ${lib.getExe pkgs.age} -r "$recipient" </dev/null >/dev/null
        done

        # Keep both wrappers and both systemd preflights intact, replacing only
        # external programs and host-specific filesystem paths.
        mkdir stubs
        cat > stubs/aven <<'SH'
        #!${pkgs.runtimeShell}
        printf 'aven %s\n' "$*" >> "$LOG"
        if [[ "$1" == "--db" ]]; then
          [[ "$2" == "$PWD/client.sqlite" ]] || exit 99
          shift 2
        fi
        case "$*" in
          "sync status --json")
            printf '%s\n' "$REPORT"
            if [[ -n "$PROBE_ERROR" ]]; then
              echo "cannot read client database" >&2
              exit 23
            fi ;;
          "config get sync.enabled")
            if [[ -n "''${CONFIG_GET_RC:-}" ]]; then
              exit "$CONFIG_GET_RC"
            fi
            echo "''${ENABLED:-true}" ;;
          "daemon status --json") echo "$DAEMON" ;;
          "daemon install"*) exit "''${INSTALL_RC:-0}" ;;
          "server setup"*) exit "''${SETUP_RC:-0}" ;;
        esac
        SH
        cat > stubs/id <<'SH'
        #!${pkgs.runtimeShell}
        case "$1" in
          -un) echo "''${OPERATOR:-jungblee}" ;;
          -u) echo "''${UID_STUB:-1000}" ;;
        esac
        SH
        cat > stubs/sudo <<'SH'
        #!${pkgs.runtimeShell}
        printf 'sudo %s\n' "$*" >> "$LOG"
        exec "$@"
        SH
        cat > stubs/systemctl <<'SH'
        #!${pkgs.runtimeShell}
        printf 'systemctl %s\n' "$*" >> "$LOG"
        unit="''${!#}"
        case "$1" in
          is-active)
            case "$unit" in
              aven-server)
                if [[ -f "$PWD/server-started" ]]; then
                  exit 0
                fi
                exit "''${SERVER_RC:-0}" ;;
              caddy) exit "''${CADDY_RC:-0}" ;;
              *) exit "''${WORKER_RC:-0}" ;;
            esac ;;
          start)
            rc="''${START_RC:-0}"
            if [[ "$rc" -eq 0 && "$unit" == "aven-server" && -z "''${SERVER_STAYS_INACTIVE:-}" ]]; then
              touch "$PWD/server-started"
            fi
            exit "$rc" ;;
          stop)
            if [[ "$unit" == "aven-server" ]]; then
              rm -f "$PWD/server-started"
            fi
            exit 0 ;;
          show)
            [[ -z "$SHOW_ERROR" ]] || exit 1
            case "$unit" in
              aven-sync) props="''${SYNC:-inactive success}" ;;
              aven-mcp) props="''${MCP:-inactive success}" ;;
              aven-mcp-tunnel) props="''${TUNNEL:-inactive success}" ;;
              *) exit 1 ;;
            esac
            read -r active result <<<"$props"
            printf 'Result=%s\nActiveState=%s\n' "$result" "$active" ;;
        esac
        SH
        chmod +x stubs/*
        substitute ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} workstation \
          --replace-fail 'export PATH="' 'export PATH="'"$PWD/stubs:" \
          --replace-fail ${lib.escapeShellArg (lib.getExe (builtins.head workstationAvenPackages.torvalds))} "$PWD/stubs/aven"
        stub_orion() {
          substitute "$1" "$2" \
            --replace-fail 'export PATH="' 'export PATH="'"$PWD/stubs:" \
            --replace-fail ${lib.escapeShellArg orionAvenBin} "$PWD/stubs/aven" \
            --replace-fail ${expectedClientDataPath} "$PWD/client.sqlite" \
            --replace-fail ${expectedDataPath} "$PWD/server.sqlite" \
            --replace-fail ${expectedTunnelTokenPath} "$PWD/tunnel-token" \
            --replace-fail ${expectedMcpTokenPath} "$PWD/mcp-token"
        }
        stub_orion ${lib.escapeShellArg (lib.getExe orionSetupPkg)} orion
        stub_orion ${lib.escapeShellArg (lib.getExe enrolledSetupPkg)} enrolled
        substitute ${lib.escapeShellArg syncPreflight} sync-condition \
          --replace-fail ${lib.escapeShellArg orionAvenBin} "$PWD/stubs/aven" \
          --replace-fail ${expectedClientDataPath} "$PWD/client.sqlite"
        substitute ${lib.escapeShellArg enrolledPreflight} mcp-condition \
          --replace-fail ${lib.escapeShellArg orionAvenBin} "$PWD/stubs/aven" \
          --replace-fail ${expectedClientDataPath} "$PWD/client.sqlite"
        chmod +x workstation orion enrolled sync-condition mcp-condition

        ${lib.getExe pkgs.python3} - <<'PY'
        import json
        import os
        from pathlib import Path
        import subprocess

        root = Path.cwd()
        log = root / "commands"
        program = "${daemonProgram}"
        install = f"aven daemon install --program {program}"
        client = f"aven --db {root}/client.sqlite"
        server = "https://${syncDomain}"
        ready = dict(version=1, state="ready", server=server)
        local = json.loads(subprocess.check_output(
            ["${orionAvenBin}", "--db", ":memory:", "sync", "status", "--json"],
            env=dict(os.environ, HOME=str(root)),
        ))
        assert local["version"] == 1 and local["state"] == "not-set-up" and local["server"] is None
        joining = dict(ready, state="join-incomplete")
        setting_up = dict(local, state="setup-incomplete")
        healthy = dict(version=1, state="healthy", installed=True, loaded=True, running=True,
                       executable_matches=True, paths=dict(program=program))

        def run(command, expected=0, *, report=ready, diagnostic=None, **env):
            log.write_text("")
            (root / "server-started").unlink(missing_ok=True)
            status = report if isinstance(report, str) else json.dumps(report)
            result = subprocess.run(
                ["./" + command.split()[0], *command.split()[1:]],
                env=dict(os.environ, LOG=str(log), REPORT=status, **env),
                capture_output=True, text=True,
            )
            calls = log.read_text().splitlines()
            context = (command, status, env, result.returncode, result.stderr, calls)
            assert result.returncode == expected, context
            if diagnostic:
                assert diagnostic in result.stderr, context
            return calls

        # Both modes must use the foreground worker selected by enrollment.
        for condition in ("sync-condition aven-sync", "mcp-condition aven-mcp"):
            assert run(condition) == [f"{client} sync status --json"]
            for report in (local, joining, setting_up):
                run(condition, 78, report=report)
            run(condition, 255, report=local, PROBE_ERROR="1", diagnostic="cannot read client database")
        assert run("sync-condition aven-mcp", 78) == []
        assert run("mcp-condition aven-sync", 78) == []

        # Single-document status is the only input allowed to authorize enrollment.
        for report in (
            "", "{bad", "null", [], {}, 42, dict(state="ready", server=server),
            dict(ready, version="1"), dict(ready, version=2), dict(version=1, server=server),
            dict(ready, state=None), dict(ready, state=1), dict(ready, state="unknown"),
            dict(version=1, state="ready"), dict(ready, server=""), dict(ready, server="  "),
            dict(ready, server=None), dict(ready, server=False), dict(ready, server={}),
            dict(version=1, state="not-set-up"), dict(local, server=server),
            dict(setting_up, server=server), dict(joining, server=None),
            json.dumps(local) + "\n" + json.dumps(ready), json.dumps(ready) + json.dumps(local),
        ):
            run("sync-condition aven-sync", 255, report=report)
        for blocked in ("key-change-pending", "access-refused", "vault-deleted"):
            report = dict(ready, state=blocked)
            run("mcp-condition aven-mcp", 255, report=report, diagnostic=blocked)
            for command in ("workstation", "workstation --join", "workstation --force",
                            "orion --join", "orion --status"):
                calls = run(command, 1, report=report, diagnostic=blocked)
                assert len(calls) == 1 and calls[0].endswith(" sync status --json"), calls

        # A failed probe can still have written a valid-looking report to stdout.
        for command in ("workstation", "workstation --join", "workstation --force",
                        "workstation --status", "orion --join", "orion --status"):
            for calls in (
                run(command, 1, report="{bad"),
                run(command, 1, report=local, PROBE_ERROR="1", diagnostic="cannot read client database"),
            ):
                assert len(calls) == 1 and calls[0].endswith(" sync status --json"), calls

        run("workstation --status", 1, UID_STUB="0", diagnostic="without sudo")
        run("workstation --status", 1, report=local)
        run("workstation --status", DAEMON=json.dumps(healthy))
        for bad_daemon in (dict(healthy, running=False), None, [], 42, dict(healthy, paths="bad")):
            run("workstation --status", 1, DAEMON=json.dumps(bad_daemon))
        for command, report, action in (
            ("workstation", local, "setup"),
            ("workstation", setting_up, "setup"),
            ("workstation --force", ready, "setup"),
            ("workstation --join", local, "join"),
            ("workstation --join", joining, "join"),
        ):
            calls = run(command, report=report, CONFIG_GET_RC="1")
            assert calls[-3:] == [f"aven sync {action}", "aven config set sync.enabled true", install], calls
            assert "aven config get sync.enabled" not in calls, calls
        assert run("workstation --daemon-only") == ["aven config set sync.enabled true", install]
        for command, report in (("workstation", joining), ("workstation --join", setting_up),
                                ("workstation --force", joining), ("orion --join", setting_up)):
            calls = run(command, 1, report=report)
            assert not any("sync join" in call or "sync setup" in call for call in calls), calls

        # A failed install leaves sync.enabled=true. Retrying must only repair the daemon.
        calls = run("workstation --join", 19, report=local, INSTALL_RC="19")
        assert calls[-3:] == ["aven sync join", "aven config set sync.enabled true", install], calls
        for command in ("workstation", "workstation --join"):
            calls = run(command, ENABLED="false")
            assert calls[-2:] == ["aven config set sync.enabled true", install], calls
            assert "aven sync join" not in calls and "aven sync setup" not in calls
            for broken in (dict(healthy, installed=False), dict(healthy, loaded=False),
                           dict(healthy, running=False), dict(healthy, paths=dict(program="/nix/store/old/bin/aven"))):
                calls = run(command, ENABLED="true", DAEMON=json.dumps(broken))
                assert calls[-1] == install and "aven daemon status --json" in calls, calls
                assert "aven sync join" not in calls and "aven sync setup" not in calls
            for state in ("healthy", "waiting"):
                calls = run(command, DAEMON=json.dumps(dict(healthy, state=state)))
                assert calls[-1] == "aven daemon status --json", calls
                assert install not in calls and "aven sync join" not in calls and "aven sync setup" not in calls

        for command in ("orion --force", "orion --join", "orion --status"):
            assert run(command, 1, OPERATOR="another-user", diagnostic="run as jungblee") == []
        (root / "server.sqlite").touch()
        setup = f"aven server setup --url {server} --data {root}/server.sqlite"
        calls = run("orion --force", SERVER_RC="3")
        assert (
            calls.index("sudo systemctl stop aven-server")
            < calls.index(setup)
            < calls.index("sudo systemctl reset-failed aven-server")
            < calls.index("sudo systemctl start aven-server")
        )
        run("orion --force", 1, SERVER_RC="3", SERVER_STAYS_INACTIVE="1", diagnostic="aven-server did not start")
        calls = run("orion --force", 17, SETUP_RC="17")
        assert calls.index("systemctl is-active --quiet aven-server") < calls.index("sudo systemctl stop aven-server")
        assert calls.index("systemctl stop aven-server") < calls.index(setup) < calls.index("sudo systemctl start aven-server")
        calls = run("orion --force", 17, SETUP_RC="17", SERVER_RC="3")
        assert "sudo systemctl stop aven-server" in calls and "systemctl start aven-server" not in calls
        run("orion --force", 17, SETUP_RC="17", START_RC="42", diagnostic="failed to restore aven-server")

        run("orion --status", report=local, SYNC="inactive exec-condition")
        calls = run("orion --status", SYNC="active success", MCP="inactive exec-condition")
        assert f"{client} sync status --json" in calls and f"{client} sync status" in calls
        run("orion --status", 1, SYNC="inactive exec-condition")
        run("orion --status", 1, SYNC="inactive success")
        run("orion --status", 1, SYNC="active success", MCP="activating exit-code")
        run("orion --status", 1, SYNC="active success", SHOW_ERROR="1")
        run("enrolled --status", report=local, MCP="inactive exec-condition")
        run("enrolled --status", MCP="active success", TUNNEL="active success")
        run("enrolled --status", 1, MCP="active success", TUNNEL="inactive success")
        run("enrolled --status", 1, MCP="inactive success", TUNNEL="active success")
        run("enrolled --status", 1, SYNC="active success", MCP="active success", TUNNEL="active success")

        run("enrolled --join", 1, diagnostic="missing client database")
        (root / "client.sqlite").touch()
        for report in (local, joining):
            calls = run("orion --join", report=report)
            assert f"{client} sync join" in calls and f"{client} config set sync.enabled true" in calls
            assert "systemctl restart aven-sync" in calls and not any("aven-mcp" in call for call in calls)
        run("orion --join", 1, WORKER_RC="3", diagnostic="aven-sync did not start")
        run("enrolled --join", 1, diagnostic="mcp-token")
        (root / "mcp-token").touch()
        run("enrolled --join", 1, diagnostic="tunnel-token")
        (root / "tunnel-token").touch()
        calls = run("enrolled --join")
        assert f"{client} sync join" not in calls and f"{client} config set sync.enabled true" in calls
        assert "systemctl restart aven-mcp aven-mcp-tunnel" in calls and "systemctl restart aven-sync" not in calls
        PY
        touch "$out"
      '';
}
