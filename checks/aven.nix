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
      tunnelUnit != null
      && (
        !(builtins.elem expectedTunnelTokenPath tunnelConditions)
        || !(builtins.elem expectedMcpTokenPath tunnelConditions)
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
    ++ lib.optional (!(hasRecoveryKey "aven-mcp-token.age")) "aven-mcp-token-rule-missing-recovery"
    ++ lib.optional (
      !(hasRecoveryKey "aven-mcp-tunnel-token.age")
    ) "aven-mcp-tunnel-token-rule-missing-recovery"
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
    ++ lib.optional (lib.any (portAllowedInScope 3746) allFirewallScopes) "aven-port-opened-in-firewall"
    ++ lib.optional (lib.any (portAllowedInScope 3747) allFirewallScopes) "aven-mcp-port-opened-in-firewall";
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
      expect_exit 2 "orion: host-setup-aven --status --join" \
        ${lib.escapeShellArg (lib.getExe orionSetupPkg)} --status --join
      expect_exit 2 "orion: host-setup-aven --join --force" \
        ${lib.escapeShellArg (lib.getExe orionSetupPkg)} --join --force
      expect_exit 2 "torvalds: host-setup-aven --status --invite" \
        ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --status --invite
      expect_exit 2 "torvalds: host-setup-aven --force --status" \
        ${lib.escapeShellArg (lib.getExe torvaldsSetupPkg)} --force --status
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
      touch "$out"
    '';
}
