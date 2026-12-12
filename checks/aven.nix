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
  mcpUnit = orion.config.systemd.services.aven-mcp or null;
  mcpSvc = if mcpUnit == null then { } else mcpUnit.serviceConfig or { };
  mcpExec = mcpSvc.ExecStart or "";
  mcpPreflight = mcpSvc.ExecStartPre or "";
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
    && builtins.any (lib.hasPrefix "age1") (avenRules.${ruleName}.publicKeys or [ ]);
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
      ]) serverExec
    ) "aven-server-not-loopback"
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
        "mcp"
        "--http"
        "--bind"
        "127.0.0.1:3747"
        "--sync"
      ]) mcpExec
    ) "aven-mcp-not-loopback-http-sync"
    ++ lib.optional (mcpUnit != null && mcpPreflight == "") "aven-mcp-preflight-missing"
    ++ lib.optional (mcpUnit != null && (mcpUnit.wantedBy or [ ]) != [ ]) "aven-mcp-unenrolled-wanted"
    ++ lib.optional (
      mcpUnit != null
      && (
        !(mcpSvc.NoNewPrivileges or false)
        || !(mcpSvc.RestrictSUIDSGID or false)
        || (mcpSvc.RestartPreventExitStatus or [ ]) != [ 78 ]
      )
    ) "aven-mcp-hardening-or-exit-78-drifted"
    ++ lib.optional (tunnelUnit == null) "aven-mcp-tunnel-unit-missing"
    ++ lib.optional (
      tunnelUnit != null && !(builtins.elem "aven-mcp.service" (tunnelUnit.requires or [ ]))
    ) "aven-mcp-tunnel-does-not-require-aven-mcp"
    ++ lib.optional (
      tunnelUnit != null && (tunnelUnit.wantedBy or [ ]) != [ ]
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
        evalMcpModule =
          mcpEnrollment:
          (import ../hosts/orion/aven.nix {
            avenPackage = builtins.head orionAvenPackages;
            inherit mcpEnrollment;
          })
            {
              config.age.secrets = {
                aven-mcp-token.path = expectedMcpTokenPath;
                aven-mcp-tunnel-token.path = expectedTunnelTokenPath;
              };
              inherit lib pkgs;
            };
        enrolled = evalMcpModule {
          tokenFile = ../hosts/orion/aven-cloudflare-dns.age;
          tunnelTokenFile = ../hosts/orion/aven-cloudflare-dns.age;
        };
        invalidMcp = evalMcpModule {
          tokenFile = ../hosts/orion/aven-cloudflare-dns.age;
          tunnelTokenFile = ../hosts/orion/aven-cloudflare-dns.age;
          tokenRecipients = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample" ];
        };
      in
      lib.optional (
        (enrolled.age.secrets.aven-mcp-token.mode or null) != "0400"
        || (enrolled.age.secrets.aven-mcp-tunnel-token.mode or null) != "0400"
      ) "enrolled-aven-mcp-secrets-mode-drifted"
      ++ lib.optional (
        (enrolled.systemd.services.aven-mcp.wantedBy or [ ]) != [ "multi-user.target" ]
        || (enrolled.systemd.services.aven-mcp-tunnel.wantedBy or [ ]) != [ "multi-user.target" ]
      ) "enrolled-aven-mcp-wanted-by-drifted"
      ++ lib.optional (
        (enrolled.systemd.services.aven-mcp.restartTriggers or [ ]) != [
          ../hosts/orion/aven-cloudflare-dns.age
        ]
        ||
          (enrolled.systemd.services.aven-mcp-tunnel.restartTriggers or [ ]) != [
            ../hosts/orion/aven-cloudflare-dns.age
          ]
      ) "enrolled-aven-mcp-restart-triggers-drifted"
      ++ lib.optional (
        !builtins.all (entry: entry.assertion) enrolled.assertions
      ) "enrolled-aven-mcp-default-recipients-assertion-failed"
      ++ lib.optional (
        !builtins.any (
          entry:
          !entry.assertion && lib.hasInfix "independent administrator age recovery recipient" entry.message
        ) invalidMcp.assertions
      ) "invalid-aven-mcp-recovery-assertion-did-not-fire"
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
      orionAvenBin = lib.getExe (builtins.head orionAvenPackages);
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

        # Exercise aven-mcp-preflight against stubbed aven sync status outputs.
        mkdir -p preflight-test
        cat > preflight-test/aven-stub <<'SH'
        #!${pkgs.runtimeShell}
        printf '%s\n' "$AVEN_STUB_JSON"
        SH
        chmod +x preflight-test/aven-stub
        substitute ${lib.escapeShellArg mcpPreflight} preflight-test/preflight \
          --replace-fail ${lib.escapeShellArg orionAvenBin} "$PWD/preflight-test/aven-stub"
        chmod +x preflight-test/preflight

        AVEN_STUB_JSON='{"state":"not-set-up","server":null}' \
          expect_exit 78 "aven-mcp-preflight unsynced" "$PWD/preflight-test/preflight"
        AVEN_STUB_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 0 "aven-mcp-preflight synced" "$PWD/preflight-test/preflight"
        AVEN_STUB_JSON='{"state":"synced","server":""}' \
          expect_exit 78 "aven-mcp-preflight empty server" "$PWD/preflight-test/preflight"
        AVEN_STUB_JSON='{bad' \
          expect_exit 1 "aven-mcp-preflight malformed JSON" "$PWD/preflight-test/preflight"
        AVEN_STUB_JSON="" \
          expect_exit 1 "aven-mcp-preflight empty output" "$PWD/preflight-test/preflight"

        # Verify workstation host-setup-aven does not treat sync.enabled=true without a joined server as configured.
        mkdir -p ws-aven-test
        cat > ws-aven-test/aven-stub <<'SH'
        #!${pkgs.runtimeShell}
        printf '%s\n' "$*" >> "$WS_AVEN_LOG"
        if [ "$1" = "config" ] && [ "$2" = "get" ] && [ "$3" = "sync.enabled" ]; then
          printf '%s\n' "''${WS_AVEN_ENABLED:-true}"
          exit 0
        fi
        if [ "$1" = "sync" ] && [ "$2" = "status" ] && [ "''${3:-}" = "--json" ]; then
          printf '%s\n' "$WS_AVEN_STATUS_JSON"
          exit 0
        fi
        exit 0
        SH
        chmod +x ws-aven-test/aven-stub
        substitute ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} ws-aven-test/host-setup-aven \
          --replace-fail ${lib.escapeShellArg (lib.getExe (builtins.head workstationAvenPackages.torvalds))} "$PWD/ws-aven-test/aven-stub"
        chmod +x ws-aven-test/host-setup-aven

        WS_AVEN_LOG="$PWD/ws-aven-test/status.log" \
        WS_AVEN_STATUS_JSON='{"state":"not-set-up","server":null}' \
          expect_exit 1 "workstation: --status fails when sync.enabled=true but not joined" \
          "$PWD/ws-aven-test/host-setup-aven" --status
        WS_AVEN_LOG="$PWD/ws-aven-test/join.log" \
        WS_AVEN_STATUS_JSON='{"state":"not-set-up","server":null}' \
          expect_exit 0 "workstation: --join runs when sync.enabled=true but not joined" \
          "$PWD/ws-aven-test/host-setup-aven" --join
        ${pkgs.gnugrep}/bin/grep -Fqx -- "sync join" "$PWD/ws-aven-test/join.log"
        WS_AVEN_LOG="$PWD/ws-aven-test/rejoin-disabled.log" \
        WS_AVEN_ENABLED=false \
        WS_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 0 "workstation: --join enables sync and installs daemon when joined with sync.enabled=false" \
          "$PWD/ws-aven-test/host-setup-aven" --join
        if ${pkgs.gnugrep}/bin/grep -Fqx -- "sync join" "$PWD/ws-aven-test/rejoin-disabled.log"; then
          echo "workstation: --join unexpectedly re-ran sync join when already joined" >&2
          exit 1
        fi
        ${pkgs.gnugrep}/bin/grep -Fqx -- "config set sync.enabled true" "$PWD/ws-aven-test/rejoin-disabled.log"
        ${pkgs.gnugrep}/bin/grep -Fqx -- "daemon install" "$PWD/ws-aven-test/rejoin-disabled.log"
        WS_AVEN_LOG="$PWD/ws-aven-test/joined-status.log" \
        WS_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 0 "workstation: --status passes when sync.enabled=true and joined" \
          "$PWD/ws-aven-test/host-setup-aven" --status
        WS_AVEN_LOG="$PWD/ws-aven-test/setup-disabled.log" \
        WS_AVEN_ENABLED=false \
        WS_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 0 "workstation: setup preserves existing join when sync.enabled=false" \
          "$PWD/ws-aven-test/host-setup-aven"
        if ${pkgs.gnugrep}/bin/grep -Fqx -- "sync setup" "$PWD/ws-aven-test/setup-disabled.log"; then
          echo "workstation: setup unexpectedly re-ran sync setup when already joined" >&2
          exit 1
        fi
        ${pkgs.gnugrep}/bin/grep -Fqx -- "config set sync.enabled true" "$PWD/ws-aven-test/setup-disabled.log"
        ${pkgs.gnugrep}/bin/grep -Fqx -- "daemon install" "$PWD/ws-aven-test/setup-disabled.log"
        WS_AVEN_LOG="$PWD/ws-aven-test/setup-force.log" \
        WS_AVEN_ENABLED=false \
        WS_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 0 "workstation: --force re-runs sync setup when already joined" \
          "$PWD/ws-aven-test/host-setup-aven" --force
        ${pkgs.gnugrep}/bin/grep -Fqx -- "sync setup" "$PWD/ws-aven-test/setup-force.log"
        WS_AVEN_LOG="$PWD/ws-aven-test/malformed-status.log" \
        WS_AVEN_STATUS_JSON='{bad' \
          expect_exit 1 "workstation: --status fails fast on malformed JSON" \
          "$PWD/ws-aven-test/host-setup-aven" --status
        WS_AVEN_LOG="$PWD/ws-aven-test/malformed-setup.log" \
        WS_AVEN_STATUS_JSON='{bad' \
          expect_exit 1 "workstation: setup fails fast on malformed JSON" \
          "$PWD/ws-aven-test/host-setup-aven"
        if ${pkgs.gnugrep}/bin/grep -Fqx -- "sync setup" "$PWD/ws-aven-test/malformed-setup.log"; then
          echo "workstation: setup unexpectedly ran sync setup after malformed JSON" >&2
          exit 1
        fi

        # Exercise Orion host-setup-aven status, --force stop, and --join MCP restart paths.
        orion_work="$PWD/orion-aven-test"
        mkdir -p "$orion_work/stubs" "$orion_work/state"
        cat > "$orion_work/stubs/aven" <<'SH'
        #!${pkgs.runtimeShell}
        printf 'aven %s\n' "$*" >> "$ORION_TEST_LOG"
        if [ "$1" = "sync" ] && [ "$2" = "status" ] && [ "''${3:-}" = "--json" ]; then
          printf '%s\n' "''${ORION_AVEN_STATUS_JSON:-}"
          exit "''${ORION_AVEN_STATUS_RC:-0}"
        fi
        exit 0
        SH
        cat > "$orion_work/stubs/systemctl" <<'SH'
        #!${pkgs.runtimeShell}
        printf 'systemctl %s\n' "$*" >> "$ORION_TEST_LOG"
        case "$1" in
          is-active)
            unit="''${!#}"
            case "$unit" in
              aven-server) exit "''${ORION_AVEN_SERVER_ACTIVE_RC:-0}" ;;
              caddy) exit "''${ORION_CADDY_ACTIVE_RC:-0}" ;;
              *) exit 0 ;;
            esac
            ;;
          show)
            unit="''${!#}"
            if [ "''${ORION_SYSTEMCTL_SHOW_FAIL:-0}" = "1" ]; then
              exit 1
            fi
            if [ "$unit" = "aven-mcp" ]; then
              printf '%s\n%s\n' "''${ORION_MCP_ACTIVE:-inactive}" "''${ORION_MCP_RESULT:-success}"
            elif [ "$unit" = "aven-mcp-tunnel" ]; then
              printf '%s\n%s\n' "''${ORION_TUNNEL_ACTIVE:-inactive}" "''${ORION_TUNNEL_RESULT:-success}"
            else
              printf 'inactive\nsuccess\n'
            fi
            exit 0
            ;;
          *)
            exit 0
            ;;
        esac
        SH
        cat > "$orion_work/stubs/sudo" <<'SH'
        #!${pkgs.runtimeShell}
        printf 'sudo %s\n' "$*" >> "$ORION_TEST_LOG"
        exec "$@"
        SH
        chmod +x "$orion_work/stubs/aven" "$orion_work/stubs/systemctl" "$orion_work/stubs/sudo"

        ${lib.getExe pkgs.python3} - \
          ${lib.escapeShellArg (lib.getExe orionSetupPkg)} \
          "$orion_work/stubs" \
          "$orion_work/state" \
          "$orion_work/host-setup-aven" <<'PY'
        import os
        import re
        import shlex
        import sys
        from pathlib import Path

        src, stubs, state_dir, out = sys.argv[1:]
        text = Path(src).read_text(encoding="utf-8")
        replacements = [
            ("AVEN_BIN", shlex.quote(f"{stubs}/aven")),
            ("SERVER_DATA_PATH", shlex.quote(f"{state_dir}/server.sqlite")),
            ("CLIENT_DATA_PATH", shlex.quote(f"{state_dir}/client.sqlite")),
            ("MCP_TOKEN_SECRET_PATH", shlex.quote(f"{state_dir}/mcp-token")),
            ("MCP_TUNNEL_SECRET_PATH", shlex.quote(f"{state_dir}/tunnel-token")),
            ("MCP_ENROLLED", '"''${ORION_TEST_MCP_ENROLLED:-false}"'),
        ]
        for key, value in replacements:
            text, count = re.subn(
                rf"^(?:export )?{key}=.*$",
                f"export {key}={value}",
                text,
                flags=re.M,
            )
            assert count == 1, f"expected 1 {key} assignment in {src}, found {count}"
        assert 'export PATH="' in text, f"missing export PATH prefix in {src}"
        text = text.replace('export PATH="', f'export PATH="{stubs}:', 1)
        Path(out).write_text(text, encoding="utf-8")
        os.chmod(out, 0o700)
        PY

        touch "$orion_work/state/server.sqlite"
        ORION_TEST_LOG="$orion_work/status-ok.log" \
        ORION_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 0 "orion: --status passes when healthy and unenrolled" \
          "$orion_work/host-setup-aven" --status

        ORION_TEST_LOG="$orion_work/status-crashloop.log" \
        ORION_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
        ORION_MCP_ACTIVE=activating \
        ORION_MCP_RESULT=exit-code \
          expect_exit 1 "orion: --status fails on crash-looping aven-mcp" \
          "$orion_work/host-setup-aven" --status

        ORION_TEST_LOG="$orion_work/status-enrolled-stopped.log" \
        ORION_TEST_MCP_ENROLLED=true \
        ORION_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
        ORION_MCP_ACTIVE=inactive \
        ORION_MCP_RESULT=success \
          expect_exit 1 "orion: --status fails when enrolled aven-mcp is stopped" \
          "$orion_work/host-setup-aven" --status

        ORION_TEST_LOG="$orion_work/status-show-fail.log" \
        ORION_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
        ORION_SYSTEMCTL_SHOW_FAIL=1 \
          expect_exit 1 "orion: --status fails when systemctl show fails" \
          "$orion_work/host-setup-aven" --status

        ORION_TEST_LOG="$orion_work/status-malformed.log" \
        ORION_AVEN_STATUS_JSON='{bad' \
          expect_exit 1 "orion: --status fails on malformed client sync JSON" \
          "$orion_work/host-setup-aven" --status

        ORION_TEST_LOG="$orion_work/force-stop.log" \
        ORION_AVEN_SERVER_ACTIVE_RC=3 \
          expect_exit 0 "orion: --force stops aven-server unconditionally even when activating" \
          "$orion_work/host-setup-aven" --force
        ${pkgs.gnugrep}/bin/grep -Fqx -- "sudo systemctl stop aven-server" "$orion_work/force-stop.log"
        ${pkgs.gnugrep}/bin/grep -Fqx -- "aven server setup --url https://orion.tailscale.jungbl33.com" "$orion_work/force-stop.log"

        ORION_TEST_LOG="$orion_work/join-missing-db.log" \
        ORION_TEST_MCP_ENROLLED=true \
        ORION_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 1 "orion: --join fails closed when enrolled and client DB is missing" \
          "$orion_work/host-setup-aven" --join

        touch "$orion_work/state/client.sqlite"
        ORION_TEST_LOG="$orion_work/join-missing-secret.log" \
        ORION_TEST_MCP_ENROLLED=true \
        ORION_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 1 "orion: --join fails closed when enrolled MCP secrets are missing" \
          "$orion_work/host-setup-aven" --join

        touch "$orion_work/state/mcp-token" "$orion_work/state/tunnel-token"
        ORION_TEST_LOG="$orion_work/join-enrolled-ok.log" \
        ORION_TEST_MCP_ENROLLED=true \
        ORION_AVEN_STATUS_JSON='{"state":"synced","server":"https://orion.tailscale.jungbl33.com"}' \
          expect_exit 0 "orion: --join restarts MCP units when enrolled and secrets exist" \
          "$orion_work/host-setup-aven" --join
        ${pkgs.gnugrep}/bin/grep -Fqx -- "systemctl restart aven-mcp" "$orion_work/join-enrolled-ok.log"
        ${pkgs.gnugrep}/bin/grep -Fqx -- "systemctl restart aven-mcp-tunnel" "$orion_work/join-enrolled-ok.log"
        touch "$out"
      '';
}
