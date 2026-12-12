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
    ++ lib.optional (loginExec == "") "rex-login-server-unit-missing"
    ++ lib.optional (serveExec == "") "rex-tailscale-serve-unit-missing"
    ++ lib.optional (lib.any (portAllowedInScope rexPort) firewallScopes) "rex-port-opened-in-firewall";
in
{
  rex-contract =
    if failures != [ ] then
      throw "Orion Rex contract failed: ${lib.concatStringsSep ", " failures}"
    else
      pkgs.runCommand "rex-contract" { } ''
        ${lib.getExe pkgs.python3} - \
          ${lib.escapeShellArg loginExec} \
          ${lib.escapeShellArg serveExec} \
          ${lib.escapeShellArg (toString rexPort)} <<'PY'
        import shlex
        import sys
        from pathlib import Path

        login_argv = shlex.split(sys.argv[1])
        serve_argv = shlex.split(sys.argv[2])
        expected_port = sys.argv[3]

        assert len(login_argv) >= 2 and Path(login_argv[0]).name == "rex" and login_argv[1] == "login-server", login_argv
        def option_values(argv, flag):
            vals = []
            i = 0
            while i < len(argv):
                if argv[i] == flag:
                    assert i + 1 < len(argv), (flag, argv)
                    vals.append(argv[i + 1])
                    i += 2
                elif argv[i].startswith(flag + "="):
                    vals.append(argv[i].split("=", 1)[1])
                    i += 1
                else:
                    i += 1
            return vals

        assert option_values(login_argv[2:], "--accounts") == ["/etc/rex/accounts.jsonc"], login_argv
        extra_listens = option_values(login_argv[2:], "--extra-listen")
        serve_sockets = [
            item.removeprefix("tailnet-serve://")
            for item in extra_listens
            if item.startswith("tailnet-serve://")
        ]
        assert len(serve_sockets) == 1 and serve_sockets[0].startswith("/"), (extra_listens, login_argv)
        expected_socket = f"unix:{serve_sockets[0]}"

        assert len(serve_argv) >= 3 and Path(serve_argv[0]).name == "tailscale" and serve_argv[1] == "serve", serve_argv
        serve_tail = serve_argv[2:]
        assert "off" not in serve_tail, serve_argv
        assert option_values(serve_tail, "--https") == [expected_port], serve_argv
        assert serve_tail[-1] == expected_socket, (serve_argv, expected_socket)
        PY
        touch "$out"
      '';
}
