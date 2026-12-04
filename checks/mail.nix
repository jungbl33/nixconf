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
  orionHome = orion.config.home-manager.users.jungblee;
  orionPkgNames = map (pkg: pkg.pname or (lib.getName pkg)) orionHome.home.packages;
  pluginSource = ../home/desktop/noctalia/plugins/fastmail-jmap;

  workstationPackages = lib.mapAttrs (
    name: host:
    let
      home = host.config.home-manager.users.jungblee;
      flectarPkgs = builtins.filter (pkg: (pkg.pname or null) == "flectar-mail") home.home.packages;
      fastmailPkgs = builtins.filter (pkg: (pkg.pname or null) == "fastmail-desktop") home.home.packages;
      aercOpenMailPkgs = builtins.filter (pkg: (lib.getName pkg) == "aerc-open-mail") home.home.packages;
      w3mPkgs = builtins.filter (pkg: (pkg.pname or null) == "w3m") home.home.packages;
      agePkgs = builtins.filter (
        pkg: (pkg.pname or null) == "age"
      ) host.config.environment.systemPackages;
      fastmailSetupPkgs = builtins.filter (
        pkg: (lib.getName pkg) == "host-setup-fastmail"
      ) host.config.environment.systemPackages;
    in
    {
      inherit
        aercOpenMailPkgs
        agePkgs
        fastmailPkgs
        fastmailSetupPkgs
        flectarPkgs
        home
        host
        w3mPkgs
        ;
    }
  ) workstations;

  torvaldsFlectarOut =
    if workstationPackages.torvalds.flectarPkgs == [ ] then
      null
    else
      (builtins.head workstationPackages.torvalds.flectarPkgs).outPath;

  rules = import ../roles/jungblee-workstation/fastmail-agenix-rules.nix;
  enrolledHosts = builtins.attrNames (import ../roles/jungblee-workstation/fastmail-enrollment.nix)
    .hosts;
  notifyRuleKeys = lib.unique (
    builtins.filter (lib.hasPrefix "age1") (rules."fastmail-jmap-notify.age".publicKeys or [ ])
  );
  mailRuleKeys = lib.unique (
    builtins.filter (lib.hasPrefix "age1") (rules."fastmail-jmap-mail.age".publicKeys or [ ])
  );

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: ws:
      let
        inherit (ws) home;
        sysCfg = ws.host.config;
        aercConf = home.home.file."${home.xdg.configHome}/aerc/aerc.conf".text or "";
        accountsConf = home.home.file."${home.xdg.configHome}/aerc/accounts.conf".text or "";
        aercFilters = home.programs.aerc.extraConfig.filters or { };
        noctaliaSettings = home.programs.noctalia.settings or { };
        noctaliaExtraPkgNames = map (pkg: pkg.pname or (lib.getName pkg)) (
          home.programs.noctalia.extraPackages or [ ]
        );
        pluginEntry = home.xdg.dataFile."noctalia/plugins/fastmail-jmap" or null;
      in
      lib.optional (ws.fastmailPkgs == [ ]) "${name}-fastmail-desktop-missing"
      ++ lib.optional (ws.flectarPkgs == [ ]) "${name}-flectar-mail-missing"
      ++ lib.optional (
        ws.flectarPkgs != [ ]
        && torvaldsFlectarOut != null
        && (builtins.head ws.flectarPkgs).outPath != torvaldsFlectarOut
      ) "${name}-flectar-mail-mismatch"
      ++ lib.optional (ws.aercOpenMailPkgs == [ ]) "${name}-aerc-open-mail-missing"
      ++ lib.optional (ws.agePkgs == [ ]) "${name}-age-package-missing"
      ++ lib.optional (ws.fastmailSetupPkgs == [ ]) "${name}-host-setup-fastmail-missing"
      ++ lib.optional (
        sysCfg.age.identityPaths != [ "/etc/age/host.key" ]
      ) "${name}-age-identity-paths-drifted"
      ++ lib.optional (ws.w3mPkgs == [ ]) "${name}-w3m-missing"
      ++ lib.optional (!(home.programs.aerc.enable or false)) "${name}-aerc-disabled"
      ++ lib.optional (
        !lib.hasInfix "unsafe-accounts-conf = true" aercConf
      ) "${name}-aerc-unsafe-accounts-conf-missing"
      ++ lib.optional (
        !lib.hasInfix "html-inline-images = true" aercConf
      ) "${name}-aerc-html-inline-images-missing"
      ++ lib.optional (!lib.hasInfix "text/html = " aercConf) "${name}-aerc-html-filter-missing"
      ++ lib.optional (
        builtins.hasAttr "image/*" aercFilters || builtins.hasAttr "application/octet-stream" aercFilters
      ) "${name}-aerc-image-filter-overrides-vaxis"
      ++ lib.optional (
        !lib.hasInfix "source = jmap+oauthbearer://me%40jungbl33.com@api.fastmail.com/jmap/session" accountsConf
      ) "${name}-aerc-jmap-source-drifted"
      ++ lib.optional (
        !lib.hasInfix "/bin/cat /run/agenix/fastmail-jmap-mail" accountsConf
      ) "${name}-aerc-agenix-token-cmd-missing"
      ++ lib.optional (
        !lib.hasInfix "outgoing = jmap://" accountsConf
      ) "${name}-aerc-jmap-outgoing-missing"
      ++ lib.optional (!lib.hasInfix "cache-state = true" accountsConf) "${name}-aerc-cache-state-missing"
      ++ lib.optional (lib.hasInfix "fmu1-" accountsConf) "${name}-aerc-plaintext-token-detected"
      ++ lib.optional (
        !builtins.elem "jungblee/fastmail-jmap" (noctaliaSettings.plugins.enabled or [ ])
      ) "${name}-noctalia-plugin-not-enabled"
      ++ lib.optional (builtins.hasAttr "source" (
        noctaliaSettings.plugins or { }
      )) "${name}-noctalia-plugins-source-overridden"
      ++ lib.optional (
        !builtins.elem "aerc-open-mail" noctaliaExtraPkgNames
      ) "${name}-noctalia-aerc-open-mail-missing"
      ++ lib.optional (
        pluginEntry == null || !(pluginEntry.enable or false) || !(pluginEntry.recursive or false)
      ) "${name}-noctalia-plugin-data-entry-missing"
    ) workstationPackages
  );

  failures =
    workstationFailures
    ++ lib.optional (builtins.elem "fastmail-desktop" orionPkgNames) "orion-unexpected-fastmail-desktop"
    ++ lib.optional (builtins.elem "flectar-mail" orionPkgNames) "orion-unexpected-flectar-mail"
    ++ lib.optional (orionHome.programs.aerc.enable or false) "orion-unexpected-aerc"
    ++ lib.optional (builtins.any (pkg: (lib.getName pkg) == "aerc-open-mail") (
      orion.config.environment.systemPackages ++ orionHome.home.packages
    )) "orion-unexpected-aerc-open-mail"
    ++ lib.optional (builtins.any (pkg: (lib.getName pkg) == "host-setup-fastmail") (
      orion.config.environment.systemPackages ++ orionHome.home.packages
    )) "orion-unexpected-host-setup-fastmail"
    ++ lib.optional (
      builtins.length notifyRuleKeys <= builtins.length enrolledHosts
    ) "fastmail-notify-rules-missing-host-or-recovery-key"
    ++ lib.optional (
      builtins.length mailRuleKeys <= builtins.length enrolledHosts
    ) "fastmail-mail-rules-missing-host-or-recovery-key";

  validatedNoctaliaConfig =
    torvalds.config.home-manager.users.jungblee.xdg.configFile."noctalia/config.toml".source;
  torvaldsFastmailSetup = builtins.head workstationPackages.torvalds.fastmailSetupPkgs;
  torvaldsAerc = torvalds.config.home-manager.users.jungblee.programs.aerc.package;
  torvaldsAercOpenMail = builtins.head workstationPackages.torvalds.aercOpenMailPkgs;

  testAercOpenMailPy = pkgs.writeText "test-aerc-open-mail.py" ''
    import json
    import os
    import pathlib
    import shlex
    import socket
    import subprocess
    import sys
    import tempfile
    import threading
    import time

    bin_path = sys.argv[1]

    def run_cmd(args, env):
        return subprocess.run(
            [bin_path, *args],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )

    def start_mock_ipc(sock_path, replies):
        requests = []
        stop_event = threading.Event()
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(str(sock_path))
        srv.listen(8)
        srv.settimeout(0.05)
        reply_idx = 0

        def loop():
            nonlocal reply_idx
            while not stop_event.is_set():
                try:
                    conn, _ = srv.accept()
                except TimeoutError:
                    continue
                except OSError:
                    break
                with conn:
                    raw = conn.makefile("r", encoding="utf-8").readline()
                    if not raw:
                        continue
                    req = json.loads(raw)
                    requests.append(req.get("arguments"))
                    if req.get("arguments") == []:
                        resp = {"error": ""}
                    elif reply_idx < len(replies):
                        resp = replies[reply_idx]
                        reply_idx += 1
                    else:
                        resp = {"error": ""}
                    conn.sendall((json.dumps(resp) + "\n").encode("utf-8"))

        t = threading.Thread(target=loop, daemon=True)
        t.start()
        return requests, stop_event, srv, t

    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)

        # Case 1: Live socket -> sends :view-uid and focuses existing Niri window without launching Ghostty.
        live_dir = root / "live"
        live_dir.mkdir()
        niri_log = live_dir / "niri.log"
        ghostty_log = live_dir / "ghostty.log"
        niri_log_quoted = shlex.quote(str(niri_log))
        niri_stub = live_dir / "niri"
        niri_stub.write_text(
            f"#!${pkgs.runtimeShell}\nif [ \"$1\" = \"msg\" ] && [ \"$2\" = \"--json\" ] && [ \"$3\" = \"windows\" ]; then\n  printf '[{{\"id\": 42, \"app_id\": \"com.jungbl33.aerc\", \"title\": \"aerc\"}}]\\n'\n  exit 0\nfi\nprintf '%s\\n' \"$*\" >> {niri_log_quoted}\nexit 0\n",
            encoding="utf-8",
        )
        niri_stub.chmod(0o755)
        ghostty_stub = live_dir / "ghostty"
        ghostty_stub.write_text(
            f"#!${pkgs.runtimeShell}\nprintf '%s\\n' \"$*\" >> {shlex.quote(str(ghostty_log))}\nexit 0\n",
            encoding="utf-8",
        )
        ghostty_stub.chmod(0o755)

        sock1 = live_dir / "aerc.sock"
        reqs1, stop1, srv1, th1 = start_mock_ipc(sock1, [{"error": ""}])
        try:
            env1 = dict(
                os.environ,
                AERC_OPEN_MAIL_SOCK=str(sock1),
                AERC_OPEN_MAIL_GHOSTTY=str(ghostty_stub),
                AERC_OPEN_MAIL_AERC="/bin/sh",
                AERC_OPEN_MAIL_NIRI=str(niri_stub),
                AERC_OPEN_MAIL_WAIT_SECONDS="2.0",
            )
            res1 = run_cmd(["M123"], env1)
            assert res1.returncode == 0, res1.stderr
            assert reqs1 == [[":view-uid", "-a", "Fastmail", "-f", "Inbox", "M123"]], reqs1
            assert "action focus-window --id 42" in niri_log.read_text(encoding="utf-8")
            assert not ghostty_log.exists(), "ghostty must not launch when IPC succeeds"

            # Case 1b: No email ID focuses existing instance via ping without calling :view-uid.
            res_ping = run_cmd([], env1)
            assert res_ping.returncode == 0, res_ping.stderr
            assert reqs1[-1] == [], reqs1
        finally:
            stop1.set()
            srv1.close()
            th1.join(timeout=2)

        # Case 2: Cold start -> launches Ghostty with custom class, retries on store readiness.
        cold_dir = root / "cold"
        cold_dir.mkdir()
        sock2 = cold_dir / "aerc.sock"
        cold_ghostty_log = cold_dir / "ghostty.log"
        ghostty_cold = cold_dir / "ghostty"
        ghostty_cold.write_text(
            f"#!${pkgs.runtimeShell}\nprintf '%s\\n' \"$*\" >> {shlex.quote(str(cold_ghostty_log))}\nexit 0\n",
            encoding="utf-8",
        )
        ghostty_cold.chmod(0o755)

        srv2_holder = []

        def delayed_server():
            time.sleep(0.2)
            r, st, sr, _ = start_mock_ipc(
                sock2,
                [{"error": "message store not ready"}, {"error": ""}],
            )
            srv2_holder.append((r, st, sr))

        starter = threading.Thread(target=delayed_server, daemon=True)
        starter.start()
        try:
            env2 = dict(
                os.environ,
                AERC_OPEN_MAIL_SOCK=str(sock2),
                AERC_OPEN_MAIL_GHOSTTY=str(ghostty_cold),
                AERC_OPEN_MAIL_AERC="/bin/sh",
                AERC_OPEN_MAIL_NIRI="/nonexistent-niri",
                AERC_OPEN_MAIL_WAIT_SECONDS="3.0",
            )
            res2 = run_cmd(["M456"], env2)
            assert res2.returncode == 0, res2.stderr
            starter.join(timeout=2)
            r2, st2, sr2 = srv2_holder[0]
            assert len(r2) == 2, f"expected 2 attempts (not ready + ok), got {r2}"
            assert r2[0] == [":view-uid", "-a", "Fastmail", "-f", "Inbox", "M456"]
            g_args = cold_ghostty_log.read_text(encoding="utf-8")
            assert "--class=com.jungbl33.aerc" in g_args, g_args
            assert "--gtk-single-instance=false" in g_args, g_args
            assert "--title=aerc" in g_args, g_args
        finally:
            if srv2_holder:
                _, st2, sr2 = srv2_holder[0]
                st2.set()
                sr2.close()

        # Case 3: Validation rejects whitespace/control chars & bogus flags with exit 2.
        res_bad_id = run_cmd(["bad id"], env2)
        assert res_bad_id.returncode == 2, res_bad_id.returncode
        res_bad_flag = run_cmd(["--bogus-flag"], env2)
        assert res_bad_flag.returncode == 2, res_bad_flag.returncode
  '';
in
{
  mail-contract =
    pkgs.runCommand "mail-contract"
      {
        nativeBuildInputs = [
          pkgs.gnugrep
          pkgs.luau
          pkgs.python3
        ];
      }
      ''
        ${
          if failures == [ ] then "" else throw "Mail contract failed: ${lib.concatStringsSep ", " failures}"
        }

        fastmail_setup=${lib.escapeShellArg (lib.getExe torvaldsFastmailSetup)}
        "$fastmail_setup" --help >/dev/null
        for bad_args in "--bogus-flag" "--notify-only --mail-only" "--rekey --force"; do
          if "$fastmail_setup" $bad_args >/dev/null 2>&1; then
            echo "host-setup-fastmail accepted $bad_args" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 2
          fi
        done
        if "$fastmail_setup" --rekey -i "" >/dev/null 2>&1; then
          echo "host-setup-fastmail accepted empty -i value" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
        if HOME="$TMPDIR/fastmail-home" NH_FLAKE="$TMPDIR/missing" "$fastmail_setup" --status >/dev/null 2>&1; then
          echo "host-setup-fastmail --status succeeded without tokens" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 1
        fi

        # Ensure Noctalia's own build-time config validator accepted plugins.enabled.
        test -s ${validatedNoctaliaConfig}
        grep -Fq 'jungblee/fastmail-jmap' ${validatedNoctaliaConfig}

        # Lint the local Noctalia plugin manifest, translations, and Luau entries.
        ${lib.getExe torvalds.config.home-manager.users.jungblee.programs.noctalia.package} plugins lint ${pluginSource}

        # Validate Nix-coupled manifest keys (not covered by noctalia plugins lint).
        python3 - ${pluginSource} <<'PY'
        import pathlib, sys, tomllib

        root = pathlib.Path(sys.argv[1])
        manifest = tomllib.loads((root / "plugin.toml").read_text(encoding="utf-8"))
        assert manifest["id"] == "jungblee/fastmail-jmap", manifest["id"]
        assert manifest.get("plugin_api") == 56, manifest.get("plugin_api")
        assert manifest.get("dependencies") == ["aerc-open-mail"], manifest.get("dependencies")

        settings = {entry["key"]: entry for entry in manifest.get("setting", [])}
        assert "token_file" in settings, settings.keys()
        assert settings["token_file"]["default"] == "/run/agenix/fastmail-jmap-notify", settings["token_file"]
        assert settings["open_command"]["default"] == "aerc-open-mail", settings["open_command"]

        panels = {entry["id"]: entry for entry in manifest.get("panel", [])}
        assert "inbox-panel" in panels and panels["inbox-panel"]["entry"] == "panel.luau", panels
        assert (root / "panel.luau").is_file()
        PY

        # Verify patched aerc (image + :view-uid patches) and aerc-open-mail helper.
        ${lib.escapeShellArg (lib.getExe torvaldsAerc)} -v >/dev/null
        ${lib.escapeShellArg (lib.getExe torvaldsAercOpenMail)} --help >/dev/null
        python3 ${testAercOpenMailPy} ${lib.escapeShellArg (lib.getExe torvaldsAercOpenMail)}

        # Execute behavioral Luau test suite against lib/jmap.luau.
        tmpdir=$(mktemp -d)
        cp -r ${pluginSource}/. "$tmpdir/"
        cp ${./mail-jmap-test.luau} "$tmpdir/test.luau"
        (cd "$tmpdir" && luau ./test.luau) | grep -Fqx "FASTMAIL_JMAP_LUAU_TESTS_PASSED"

        touch "$out"
      '';
}
