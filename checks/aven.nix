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
  getUserEnv = import ./user-env.nix { inherit lib; };
  syncDomain = "orion.tailscale.jungbl33.com";
  orionAvenPackages =
    builtins.filter (pkg: (pkg.pname or null) == "aven")
      (getUserEnv orion).packages;
  orionAvenBin =
    if orionAvenPackages == [ ] then null else lib.getExe (builtins.head orionAvenPackages);
  workstationAvenPackages = lib.mapAttrs (
    _: host:
    builtins.filter (
      pkg: (pkg.pname or null) == "aven-desktop"
    ) host.config.hjem.users.jungblee.packages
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
  syncCondition = syncSvc.ExecCondition or "";
  expectedDataPath = "/home/jungblee/.local/state/aven/server/sync-server.sqlite";
  expectedClientDataPath = "/home/jungblee/.local/state/aven/db.sqlite";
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
      lib.optional (pkgsFound == [ ]) "${name}-aven-desktop-package-missing"
      ++ lib.optional (
        name != "torvalds"
        && pkgsFound != [ ]
        && torvaldsAvenOutPath != null
        && (builtins.head pkgsFound).outPath != torvaldsAvenOutPath
      ) "${name}-aven-desktop-package-mismatch"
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
      || (syncUnit.wantedBy or [ ]) != [ "multi-user.target" ]
      || (syncSvc.User or null) != "jungblee"
      || !(syncSvc.NoNewPrivileges or false)
      || !(syncSvc.RestrictSUIDSGID or false)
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
    ++ lib.optional (orion.config.systemd.services ? aven-mcp) "retired-aven-mcp-unit-present"
    ++ lib.optional (orion.config.systemd.services ? aven-mcp-tunnel) "retired-aven-mcp-tunnel-present"
    ++ lib.optional (lib.any (portAllowedInScope 3746) allFirewallScopes) "aven-port-opened-in-firewall";
in
{
  aven-contract =
    let
      findSetup = builtins.filter (p: (lib.getName p) == "host-setup-aven");
      orionSetupPkgs = findSetup orion.config.environment.systemPackages;
      hjemSetupPkgs = host: findSetup (host.config.hjem.users.jungblee.packages or [ ]);
      neumannSetupPkgs = hjemSetupPkgs neumann;
      torvaldsSetupPkgs = hjemSetupPkgs torvalds;
      turingSetupPkgs = hjemSetupPkgs turing;
    in
    assert builtins.length orionSetupPkgs == 1;
    assert builtins.length neumannSetupPkgs == 1;
    assert builtins.length torvaldsSetupPkgs == 1;
    assert builtins.length turingSetupPkgs == 1;
    let
      orionSetupPkg = builtins.head orionSetupPkgs;
      torvaldsSetupPkg = builtins.head torvaldsSetupPkgs;
      daemonProgram = "/etc/profiles/per-user/jungblee/bin/aven";
    in
    if failures != [ ] then
      throw "Aven contract failed: ${lib.concatStringsSep ", " failures}"
    else
      pkgs.runCommand "aven-contract" { } ''
        for kdl in ${
          lib.escapeShellArgs (
            map (host: "${host.config.hjem.users.jungblee.xdg.config.files."niri/config.kdl".source}") (
              builtins.attrValues workstations
            )
          )
        }; do
          if ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg (lib.getExe (builtins.head workstationAvenPackages.torvalds))} "$kdl"; then
            echo "workstation niri config still binds aven-desktop directly: $kdl" >&2
            exit 1
          fi
        done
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

        # Keep the wrappers and systemd preflight intact, replacing only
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
        substitute ${lib.escapeShellArg (lib.getExe orionSetupPkg)} orion \
          --replace-fail 'export PATH="' 'export PATH="'"$PWD/stubs:" \
          --replace-fail ${lib.escapeShellArg orionAvenBin} "$PWD/stubs/aven" \
          --replace-fail ${expectedClientDataPath} "$PWD/client.sqlite" \
          --replace-fail ${expectedDataPath} "$PWD/server.sqlite"
        chmod +x workstation orion

        ${lib.getExe pkgs.python3} - ${lib.escapeShellArg syncCondition} <<'PY'
        import json
        import os
        from pathlib import Path
        import subprocess
        import sys

        root = Path.cwd()
        log = root / "commands"
        preflight_src = Path(sys.argv[1]).read_text()
        preflight_path = root / "aven-sync-preflight"
        preflight_path.write_text(
            preflight_src.replace("${orionAvenBin}", str(root / "stubs/aven"))
                         .replace("${expectedClientDataPath}", str(root / "client.sqlite"))
        )
        preflight_path.chmod(0o700)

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

        assert run("aven-sync-preflight") == [f"{client} sync status --json"]
        for report in (local, joining, setting_up):
            run("aven-sync-preflight", 78, report=report)
        run("aven-sync-preflight", 255, report=local, PROBE_ERROR="1", diagnostic="cannot read client database")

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
            run("aven-sync-preflight", 255, report=report)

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
            run("aven-sync-preflight", 255, report=report, diagnostic=blocked)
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
            "systemctl status acme-${syncDomain} caddy aven-server aven-sync --no-pager",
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
        calls = run("orion --status", SYNC="active success")
        assert f"{client} sync status --json" in calls and f"{client} sync status" in calls
        assert mutations(calls) == [], calls
        assert mutations(run("orion --status", 1, SYNC="inactive exec-condition")) == []
        assert mutations(run("orion --status", 1, SYNC="inactive success")) == []
        assert mutations(run("orion --status", 1, SYNC="active exit-code")) == []
        assert mutations(run("orion --status", 1, SYNC="active success", SHOW_ERROR="1")) == []

        (root / "client.sqlite").unlink()
        run("orion --join", 1, diagnostic="missing client database")
        (root / "client.sqlite").touch()
        for report in (local, joining):
            calls = run("orion --join", report=report)
            assert f"{client} sync join" in calls and f"{client} config set sync.enabled true" in calls
            assert "systemctl restart aven-sync" in calls
        run("orion --join", 1, WORKER_RC="3", diagnostic="aven-sync did not start")
        PY
        touch "$out"
      '';
}
