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
  # These are evaluation-only paths. Neither bearer token belongs in the test.
  tokenFiles = {
    tokenFile = ../hosts/orion/aven-mcp-token.age;
    tunnelTokenFile = ../hosts/orion/aven-mcp-tunnel-token.age;
  };
  fixtureTokenFiles = {
    tokenFile = builtins.toFile "aven-mcp-token.age" "fixture-mcp-token\n";
    tunnelTokenFile = builtins.toFile "aven-mcp-tunnel-token.age" "fixture-mcp-tunnel-token\n";
  };
  evalMcpModule =
    {
      mcpEnrollment ? tokenFiles,
      agenixRules ? null,
      tunnelPath ? expectedTunnelTokenPath,
    }:
    (import ../hosts/orion/aven.nix (
      {
        avenPackage = builtins.head orionAvenPackages;
        inherit mcpEnrollment;
      }
      // lib.optionalAttrs (agenixRules != null) { inherit agenixRules; }
    ))
      {
        config.age.secrets = {
          aven-mcp-token.path = expectedMcpTokenPath;
          aven-mcp-tunnel-token.path = tunnelPath;
        };
        inherit lib pkgs;
      };
  unenrolled = evalMcpModule { mcpEnrollment = null; };
  unenrolledUnits = unenrolled.systemd.services;
  enrolled = evalMcpModule { };
  enrolledUnits = enrolled.systemd.services;
  orionMcpEnrolled = orion.config.age.secrets ? aven-mcp-token;
  enrolledWithFixtures = evalMcpModule { mcpEnrollment = fixtureTokenFiles; };
  enrolledTokenRotated = evalMcpModule {
    mcpEnrollment = fixtureTokenFiles // {
      tokenFile = builtins.toFile "aven-mcp-token.age" "fixture-mcp-token-rotated\n";
    };
  };
  enrolledTunnelRotated = evalMcpModule {
    mcpEnrollment = fixtureTokenFiles // {
      tunnelTokenFile = builtins.toFile "aven-mcp-tunnel-token.age" "fixture-mcp-tunnel-token-rotated\n";
    };
  };
  workerConditions = units: {
    aven-sync = units.aven-sync.serviceConfig.ExecCondition or "";
    aven-mcp = units.aven-mcp.serviceConfig.ExecCondition or "";
  };
  preflights = {
    unenrolled = workerConditions unenrolledUnits;
    enrolled = workerConditions enrolledUnits;
  };
  handoffOk =
    isEnrolled: units:
    let
      sync = units.aven-sync or { };
      mcp = units.aven-mcp or { };
      tunnel = units.aven-mcp-tunnel or { };
    in
    (sync.wantedBy or [ ]) == (lib.optionals (!isEnrolled) [ "multi-user.target" ])
    && (sync.restartIfChanged or null) == (!isEnrolled)
    && (sync.unitConfig.RefuseManualStart or null) == isEnrolled
    && (mcp.wantedBy or [ ]) == (lib.optionals isEnrolled [ "multi-user.target" ])
    && (mcp.restartIfChanged or null) == isEnrolled
    && (mcp.unitConfig.RefuseManualStart or null) == (!isEnrolled)
    && (tunnel.wantedBy or [ ]) == (lib.optionals isEnrolled [ "multi-user.target" ])
    && (tunnel.restartIfChanged or null) == isEnrolled
    && (tunnel.unitConfig.RefuseManualStart or null) == (!isEnrolled)
    && (builtins.elem "aven-mcp-tunnel.service" (mcp.wants or [ ])) == isEnrolled;
  acceptsEnrollment = args: builtins.all (entry: entry.assertion) (evalMcpModule args).assertions;
  systemdHelpers = import ./systemd-helpers.nix { inherit lib; };
  hasStartLimit =
    unit:
    systemdHelpers.hasReachableStartLimit {
      restart = unit.serviceConfig.Restart or null;
      interval = unit.unitConfig.StartLimitIntervalSec or null;
      burst = unit.unitConfig.StartLimitBurst or null;
      restartSec = unit.serviceConfig.RestartSec or null;
    };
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
        name != "torvalds"
        && pkgsFound != [ ]
        && torvaldsAvenOutPath != null
        && (builtins.head pkgsFound).outPath != torvaldsAvenOutPath
      ) "${name}-aven-desktop-package-mismatch"
      ++ lib.optional (
        (avenBind._props.repeat or true) != false || (avenBind.spawn or null) != expectedSpawn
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
      orionAvenBin != null
      &&
        serverExec != lib.escapeShellArgs [
          orionAvenBin
          "server"
          "--bind"
          "127.0.0.1:3746"
          "--data"
          expectedDataPath
        ]
    ) "aven-server-bind-or-storage-drifted"
    ++ lib.optional (
      serverUnit != null && !(hasStartLimit serverUnit)
    ) "aven-server-start-limit-drifted"
    ++ lib.optional (
      (syncUnit.unitConfig.ConditionPathExists or null) != expectedClientDataPath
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
    ) "aven-sync-worker-drifted"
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
      orionAvenBin != null
      &&
        mcpExec != lib.escapeShellArgs [
          orionAvenBin
          "--db"
          expectedClientDataPath
          "mcp"
          "--http"
          "--bind"
          "127.0.0.1:3747"
          "--sync"
        ]
    ) "aven-mcp-not-loopback-http-sync"
    ++ lib.optional (mcpUnit != null && !(hasStartLimit mcpUnit)) "aven-mcp-start-limit-drifted"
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
      tunnelUnit != null && !(hasStartLimit tunnelUnit)
    ) "aven-mcp-tunnel-start-limit-drifted"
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
      tunnelExec != lib.escapeShellArgs [
        (lib.getExe orion.pkgs.cloudflared)
        "tunnel"
        "--no-autoupdate"
        "--metrics"
        "127.0.0.1:0"
        "run"
      ]
    ) "aven-mcp-tunnel-command-drifted"
    ++ lib.optional (
      !(handoffOk orionMcpEnrolled orion.config.systemd.services)
    ) "orion-aven-handoff-drifted"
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
      ++ lib.optional (!(handoffOk false unenrolledUnits)) "unenrolled-aven-handoff-drifted"
      ++ lib.optional (!(handoffOk true enrolledUnits)) "enrolled-aven-mcp-handoff-drifted"
      ++ lib.optional (
        let
          isContentTrigger =
            triggers:
            triggers != [ ]
            && builtins.all (
              entry:
              builtins.isString entry
              && entry != ""
              && !(builtins.hasContext entry)
              && !(lib.hasInfix "/nix/store/" entry)
            ) triggers;
          mcpTrigger = enrolledWithFixtures.systemd.services.aven-mcp.restartTriggers;
          tunnelTrigger = enrolledWithFixtures.systemd.services.aven-mcp-tunnel.restartTriggers;
        in
        !(isContentTrigger mcpTrigger)
        || !(isContentTrigger tunnelTrigger)
        || enrolledTokenRotated.systemd.services.aven-mcp.restartTriggers == mcpTrigger
        || enrolledTokenRotated.systemd.services.aven-mcp-tunnel.restartTriggers != tunnelTrigger
        || enrolledTunnelRotated.systemd.services.aven-mcp-tunnel.restartTriggers == tunnelTrigger
        || enrolledTunnelRotated.systemd.services.aven-mcp.restartTriggers != mcpTrigger
      ) "enrolled-aven-mcp-restart-triggers-drifted"
      ++ lib.optional (!(acceptsEnrollment { })) "rejected-valid-mcp-enrollment"
      ++ lib.optional (
        let
          recoveryKey = builtins.elemAt avenRules."aven-mcp-token.age".publicKeys 1;
        in
        acceptsKeys "aven-mcp-token.age" [
          recoveryKey
          recoveryKey
        ]
      ) "accepted-missing-ssh-host-key"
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
              "age1qqqq"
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
      unenrolledSetupPkgs = findSetup unenrolled.environment.systemPackages;
      enrolledSetupPkgs = findSetup enrolled.environment.systemPackages;
      hmSetupPkgs = host: findSetup (host.config.home-manager.users.jungblee.home.packages or [ ]);
      neumannSetupPkgs = hmSetupPkgs neumann;
      torvaldsSetupPkgs = hmSetupPkgs torvalds;
      turingSetupPkgs = hmSetupPkgs turing;
    in
    assert builtins.length orionSetupPkgs == 1;
    assert builtins.length unenrolledSetupPkgs == 1;
    assert builtins.length enrolledSetupPkgs == 1;
    assert builtins.length neumannSetupPkgs == 1;
    assert builtins.length torvaldsSetupPkgs == 1;
    assert builtins.length turingSetupPkgs == 1;
    let
      orionSetupPkg = builtins.head orionSetupPkgs;
      unenrolledSetupPkg = builtins.head unenrolledSetupPkgs;
      torvaldsSetupPkg = builtins.head torvaldsSetupPkgs;
      enrolledSetupPkg = builtins.head enrolledSetupPkgs;
      daemonProgram = "${torvalds.config.home-manager.users.jungblee.home.profileDirectory}/bin/aven";
    in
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

        # In addition to the module's format check, verify the actual keys' checksums.
        for recipient in ${
          lib.escapeShellArgs (
            lib.unique (lib.concatMap (rule: rule.publicKeys) (builtins.attrValues avenRules))
          )
        }; do
          ${lib.getExe pkgs.age} -r "$recipient" </dev/null >/dev/null
        done

        # Keep the wrappers and systemd preflights intact, replacing only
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
          "daemon status --json")
            printf '%s\n' "''${DAEMON:-}"
            exit "''${DAEMON_RC:-0}" ;;
          "daemon install"*) exit "''${INSTALL_RC:-0}" ;;
          "server setup"*)
            if [[ -n "''${SETUP_SIGNAL:-}" ]]; then
              kill "-$SETUP_SIGNAL" "$PPID"
              exit 0
            fi
            exit "''${SETUP_RC:-0}" ;;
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
        if [[ -n "''${SUDO_STOP_FAIL:-}" && "$*" == "systemctl stop aven-server" ]]; then
          exit 1
        fi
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
                if [[ -f "$PWD/server-stopped" ]]; then
                  exit 3
                fi
                exit "''${SERVER_RC:-0}" ;;
              caddy) exit 0 ;;
              *) exit "''${WORKER_RC:-0}" ;;
            esac ;;
          start)
            rc="''${START_RC:-0}"
            if [[ "$rc" -eq 0 && "$unit" == "aven-server" && -z "''${SERVER_STAYS_INACTIVE:-}" ]]; then
              rm -f "$PWD/server-stopped"
              touch "$PWD/server-started"
            fi
            exit "$rc" ;;
          stop)
            if [[ "$unit" == "aven-server" ]]; then
              rm -f "$PWD/server-started"
              touch "$PWD/server-stopped"
              if [[ -n "''${STOP_SIGNAL:-}" ]]; then
                kill "-$STOP_SIGNAL" "$PPID"
                exit 0
              fi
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
        stub_orion ${lib.escapeShellArg (lib.getExe unenrolledSetupPkg)} orion
        stub_orion ${lib.escapeShellArg (lib.getExe enrolledSetupPkg)} enrolled
        chmod +x workstation orion enrolled

        ${lib.getExe pkgs.python3} - ${lib.escapeShellArg (builtins.toJSON preflights)} <<'PY'
        import json
        import os
        from pathlib import Path
        import shlex
        import subprocess
        import sys

        root = Path.cwd()
        log = root / "commands"
        preflights = json.loads(sys.argv[1])
        program = "${daemonProgram}"
        enable = "aven config set sync.enabled true"
        install = f"aven daemon install --program {program}"
        daemon_status = "aven daemon status --json"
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
            (root / "server-stopped").unlink(missing_ok=True)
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

        def preflight(mode, unit):
            argv = shlex.split(preflights[mode][unit])
            assert len(argv) == 2 and argv[1] == unit, (mode, unit, argv)
            script = Path(argv[0]).read_text()
            path = root / f"{mode}-{unit}"
            path.write_text(script.replace("${orionAvenBin}", str(root / "stubs/aven"))
                                  .replace("${expectedClientDataPath}", str(root / "client.sqlite")))
            path.chmod(0o700)
            return f"{path.name} {argv[1]}"

        # Exercise each unit's own ExecCondition, including the disabled worker.
        sync_condition = preflight("unenrolled", "aven-sync")
        mcp_condition = preflight("enrolled", "aven-mcp")
        for condition in (sync_condition, mcp_condition):
            assert run(condition) == [f"{client} sync status --json"]
            for report in (local, joining, setting_up):
                run(condition, 78, report=report)
            run(condition, 255, report=local, PROBE_ERROR="1", diagnostic="cannot read client database")
        assert run(preflight("unenrolled", "aven-mcp"), 78) == []
        assert run(preflight("enrolled", "aven-sync"), 78) == []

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
            run(sync_condition, 255, report=report)
        # Orion --status with absent client DB must never invoke `aven --db ... sync status`
        # (which would create/migrate an empty SQLite DB and flip ConditionPathExists).
        (root / "server.sqlite").touch()
        absent_calls = run("orion --status", report=ready, SYNC="inactive exec-condition")
        assert not any("sync status" in call for call in absent_calls), absent_calls
        assert not (root / "client.sqlite").exists()

        # Touch client.sqlite for subsequent Orion --status tests that inspect an existing client DB.
        (root / "client.sqlite").touch()
        for blocked in ("key-change-pending", "access-refused", "vault-deleted"):
            report = dict(ready, state=blocked)
            run(mcp_condition, 255, report=report, diagnostic=blocked)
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

        readonly_probes = {
            "aven sync status --json",
            "aven sync status",
            "aven config get sync.enabled",
            daemon_status,
            f"{client} sync status --json",
            f"{client} sync status",
            "systemctl is-active --quiet aven-server",
            "systemctl is-active --quiet caddy",
            "systemctl show -p ActiveState -p Result aven-sync",
            "systemctl show -p ActiveState -p Result aven-mcp",
            "systemctl show -p ActiveState -p Result aven-mcp-tunnel",
            "systemctl status acme-${syncDomain} caddy aven-server aven-sync aven-mcp aven-mcp-tunnel --no-pager",
        }
        def mutations(calls):
            return [call for call in calls if call not in readonly_probes]

        assert run("workstation --status", 1, UID_STUB="0", diagnostic="without sudo") == []
        assert mutations(run("workstation --status", 1, report=local, DAEMON=json.dumps(healthy))) == []
        assert mutations(run("workstation --status", DAEMON=json.dumps(healthy))) == []
        for bad_daemon in (
            dict(healthy, running=False),
            dict(healthy, installed=False, executable_matches=None),
            dict(healthy, state="blocked"),
            None, [], 42, dict(healthy, paths="bad"),
        ):
            assert mutations(run("workstation --status", 1, DAEMON=json.dumps(bad_daemon))) == []
        assert mutations(run("workstation --status", 1, DAEMON=json.dumps(healthy), DAEMON_RC="23", diagnostic="cannot observe daemon status")) == []
        for command, report, action in (
            ("workstation", local, "setup"),
            ("workstation", setting_up, "setup"),
            ("workstation --join", local, "join"),
            ("workstation --join", joining, "join"),
        ):
            calls = run(command, report=report, CONFIG_GET_RC="1")
            assert mutations(calls) == [f"aven sync {action}", enable, install], calls
        # Upstream `aven sync setup` refuses already-enrolled clients; --force must refuse cleanly without calling setup.
        force_calls = run("workstation --force", 1, report=ready, diagnostic="already configured")
        assert mutations(force_calls) == [], force_calls
        calls = run("workstation --daemon-only", report="{bad", CONFIG_GET_RC="1")
        assert mutations(calls) == [enable, install], calls
        for command, report in (("workstation", joining), ("workstation --join", setting_up),
                                ("workstation --force", joining), ("orion --join", setting_up)):
            calls = run(command, 1, report=report)
            assert mutations(calls) == [], calls

        # A failed install leaves sync.enabled=true. Retrying must repair actual installation faults
        # (including upstream `executable_matches: null` when the unit is absent), refuse reinstalling
        # on sync-level `blocked` faults, and abort on unobservable/unknown daemon reports.
        calls = run("workstation --join", 19, report=local, INSTALL_RC="19")
        assert mutations(calls) == ["aven sync join", enable, install], calls
        for command in ("workstation", "workstation --join"):
            calls = run(command, ENABLED="false", DAEMON=json.dumps(healthy))
            assert mutations(calls) == [enable, install], calls
            for broken in (
                dict(healthy, installed=False, loaded=False, running=False, executable_matches=None),
                dict(healthy, loaded=False),
                dict(healthy, running=False),
                dict(healthy, paths=dict(program="/nix/store/old/bin/aven"), executable_matches=False),
            ):
                calls = run(command, ENABLED="true", DAEMON=json.dumps(broken))
                assert mutations(calls) in ([install], [enable, install]), calls
                assert daemon_status in calls and calls.index(daemon_status) < calls.index(install), calls
            for sync_fault in ("blocked", "degraded"):
                calls = run(command, 1, ENABLED="true", DAEMON=json.dumps(dict(healthy, state=sync_fault)), diagnostic="refusing reinstall")
                assert daemon_status in calls and mutations(calls) == [], calls
            for bad_env in (
                dict(DAEMON=json.dumps(healthy), DAEMON_RC="23"),
                dict(DAEMON="{truncated"),
                dict(DAEMON=json.dumps(dict(healthy, version=2))),
                dict(DAEMON=json.dumps(dict(healthy, state="some-future-state"))),
                dict(DAEMON=json.dumps(dict(healthy, paths=dict(program=False)))),
                dict(DAEMON="null"),
            ):
                calls = run(command, 1, ENABLED="true", diagnostic="refusing automatic repair", **bad_env)
                assert daemon_status in calls and mutations(calls) == [], calls
            for state in ("healthy", "waiting"):
                calls = run(command, DAEMON=json.dumps(dict(healthy, state=state)))
                assert daemon_status in calls and mutations(calls) == [], calls

        for command in ("orion --force", "orion --join", "orion --status"):
            assert run(command, 1, OPERATOR="another-user", diagnostic="run as jungblee") == []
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
        calls = run("orion --force", 143, SETUP_SIGNAL="TERM")
        assert calls.index("systemctl stop aven-server") < calls.index(setup) < calls.index("sudo systemctl start aven-server")
        # SIGTERM arriving right after stop must still restore aven-server; sudo cancel before stop must not re-prompt start.
        calls = run("orion --force", 143, STOP_SIGNAL="TERM")
        assert calls.index("systemctl stop aven-server") < calls.index("sudo systemctl start aven-server")
        assert setup not in calls
        calls = run("orion --force", 1, SUDO_STOP_FAIL="1")
        assert "sudo systemctl stop aven-server" in calls
        assert "systemctl stop aven-server" not in calls
        assert setup not in calls
        assert "sudo systemctl start aven-server" not in calls
        calls = run("orion --force", 17, SETUP_RC="17", SERVER_RC="3")
        assert "sudo systemctl stop aven-server" in calls and "systemctl start aven-server" not in calls
        run("orion --force", 17, SETUP_RC="17", START_RC="42", diagnostic="failed to restore aven-server")

        assert mutations(run("orion --status", report=local, SYNC="inactive exec-condition")) == []
        for incomplete in (joining, setting_up):
            assert mutations(run("orion --status", 1, report=incomplete, SYNC="inactive exec-condition", diagnostic=incomplete["state"])) == []
            assert mutations(run("enrolled --status", 1, report=incomplete, MCP="inactive exec-condition", diagnostic=incomplete["state"])) == []
        calls = run("orion --status", SYNC="active success", MCP="inactive exec-condition")
        assert f"{client} sync status --json" in calls and f"{client} sync status" in calls
        assert mutations(calls) == [], calls
        assert mutations(run("orion --status", 1, SYNC="inactive exec-condition")) == []
        assert mutations(run("orion --status", 1, SYNC="inactive success")) == []
        assert mutations(run("orion --status", 1, SYNC="active exit-code")) == []
        assert mutations(run("orion --status", 1, SYNC="active success", MCP="activating success")) == []
        assert mutations(run("orion --status", 1, SYNC="active success", MCP="inactive exit-code")) == []
        assert mutations(run("orion --status", 1, SYNC="active success", SHOW_ERROR="1")) == []
        assert mutations(run("enrolled --status", report=local, MCP="inactive exec-condition")) == []
        assert mutations(run("enrolled --status", MCP="active success", TUNNEL="active success")) == []
        assert mutations(run("enrolled --status", 1, MCP="active success", TUNNEL="inactive success")) == []
        assert mutations(run("enrolled --status", 1, MCP="inactive success", TUNNEL="active success")) == []
        assert mutations(run("enrolled --status", 1, SYNC="active success", MCP="active success", TUNNEL="active success")) == []

        (root / "client.sqlite").unlink()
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
