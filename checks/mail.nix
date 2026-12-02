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
    _: host:
    let
      home = host.config.home-manager.users.jungblee;
      flectarPkgs = builtins.filter (pkg: (pkg.pname or null) == "flectar-mail") home.home.packages;
      fastmailPkgs = builtins.filter (pkg: (pkg.pname or null) == "fastmail-desktop") home.home.packages;
      libnotifyPkgs = builtins.filter (pkg: (pkg.pname or null) == "libnotify") home.home.packages;
      libsecretPkgs = builtins.filter (pkg: (pkg.pname or null) == "libsecret") home.home.packages;
      w3mPkgs = builtins.filter (pkg: (pkg.pname or null) == "w3m") home.home.packages;
    in
    {
      inherit
        fastmailPkgs
        flectarPkgs
        home
        libnotifyPkgs
        libsecretPkgs
        w3mPkgs
        ;
    }
  ) workstations;

  torvaldsFlectarOut =
    if workstationPackages.torvalds.flectarPkgs == [ ] then
      null
    else
      (builtins.head workstationPackages.torvalds.flectarPkgs).outPath;

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: ws:
      let
        inherit (ws) home;
        aercConf = home.home.file."${home.xdg.configHome}/aerc/aerc.conf".text or "";
        accountsConf = home.home.file."${home.xdg.configHome}/aerc/accounts.conf".text or "";
        aercFilters = home.programs.aerc.extraConfig.filters or { };
        aercOpeners = home.programs.aerc.extraConfig.openers or { };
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
      ++ lib.optional (ws.libnotifyPkgs == [ ]) "${name}-libnotify-missing"
      ++ lib.optional (ws.libsecretPkgs == [ ]) "${name}-libsecret-missing"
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
        !(builtins.hasAttr "application/octet-stream" aercFilters)
      ) "${name}-aerc-octet-stream-filter-missing"
      ++ lib.optional (builtins.hasAttr "image/*" aercFilters) "${name}-aerc-image-filter-overrides-vaxis"
      ++ lib.optional (
        (aercOpeners."text/html" or null) != "xdg-open"
        || (aercOpeners."image/*" or null) != "xdg-open"
        || (aercOpeners."application/octet-stream" or null) != "xdg-open"
      ) "${name}-aerc-openers-incomplete"
      ++ lib.optional (
        !lib.hasInfix "source = jmap+oauthbearer://me%40jungbl33.com@api.fastmail.com/jmap/session" accountsConf
      ) "${name}-aerc-jmap-source-drifted"
      ++ lib.optional (
        !lib.hasInfix "secret-tool lookup service fastmail scope mail account me@jungbl33.com" accountsConf
      ) "${name}-aerc-secret-tool-cmd-missing"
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
        !builtins.elem "libnotify" noctaliaExtraPkgNames || !builtins.elem "libsecret" noctaliaExtraPkgNames
      ) "${name}-noctalia-extra-packages-missing"
      ++ lib.optional (
        pluginEntry == null || !(pluginEntry.enable or false) || !(pluginEntry.recursive or false)
      ) "${name}-noctalia-plugin-data-entry-missing"
    ) workstationPackages
  );

  failures =
    workstationFailures
    ++ lib.optional (builtins.elem "fastmail-desktop" orionPkgNames) "orion-unexpected-fastmail-desktop"
    ++ lib.optional (builtins.elem "flectar-mail" orionPkgNames) "orion-unexpected-flectar-mail"
    ++ lib.optional (orionHome.programs.aerc.enable or false) "orion-unexpected-aerc";

  validatedNoctaliaConfig =
    torvalds.config.home-manager.users.jungblee.xdg.configFile."noctalia/config.toml".source;
  torvaldsOctetStreamFilterCmd =
    torvalds.config.home-manager.users.jungblee.programs.aerc.extraConfig.filters."application/octet-stream"
      or "";
  torvaldsOctetStreamFilterBin = lib.removePrefix "! " torvaldsOctetStreamFilterCmd;
in
{
  mail-contract =
    pkgs.runCommand "mail-contract"
      {
        nativeBuildInputs = [
          pkgs.luau
          pkgs.python3
        ];
      }
      ''
        ${
          if failures == [ ] then "" else throw "Mail contract failed: ${lib.concatStringsSep ", " failures}"
        }

        # Exercise the aerc octet-stream filter on PNG, text, and opaque binary payloads,
        # plus verify that TTY image rendering stays alive so aerc does not tear down vterm.
        python3 - ${torvaldsOctetStreamFilterBin} <<'PY'
        import base64, os, pty, select, subprocess, sys, time

        filter_bin = sys.argv[1]
        png_1x1 = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )
        res_img = subprocess.run([filter_bin], input=png_1x1, capture_output=True, check=True)
        assert b"\x1bP" in res_img.stdout and b"\x1b\\" in res_img.stdout, res_img.stdout[:80]

        res_txt = subprocess.run([filter_bin], input=b"hello from attachment\n", capture_output=True, check=True)
        assert res_txt.stdout == b"hello from attachment\n", res_txt.stdout

        env = dict(os.environ, AERC_FILENAME="archive.bin")
        res_bin = subprocess.run([filter_bin], input=bytes(range(32)), capture_output=True, check=True, env=env)
        out = res_bin.stdout.decode("utf-8", errors="replace")
        assert "Attachment: archive.bin" in out and "Use :open" in out, out

        master_fd, slave_fd = pty.openpty()
        try:
            proc = subprocess.Popen(
                [filter_bin],
                stdin=subprocess.PIPE,
                stdout=slave_fd,
                stderr=slave_fd,
                env=dict(os.environ, COLUMNS="80", LINES="24"),
            )
            os.close(slave_fd)
            slave_fd = -1
            proc.stdin.write(png_1x1)
            proc.stdin.close()

            buf = bytearray()
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and b"\x1b\\" not in buf:
                r, _, _ = select.select([master_fd], [], [], 0.2)
                if r:
                    buf.extend(os.read(master_fd, 4096))
            assert b"\x1bP" in buf and b"\x1b\\" in buf, bytes(buf[:80])
            time.sleep(0.2)
            assert proc.poll() is None, f"filter exited early on PTY with {proc.returncode}"
            proc.terminate()
            proc.wait(timeout=5)
        finally:
            if slave_fd >= 0:
                os.close(slave_fd)
            os.close(master_fd)
        PY

        # Ensure Noctalia's own build-time config validator accepted plugins.enabled.
        test -s ${validatedNoctaliaConfig}
        grep -Fq 'jungblee/fastmail-jmap' ${validatedNoctaliaConfig}

        # Lint the local Noctalia plugin manifest, translations, and Luau entries.
        ${lib.getExe torvalds.config.home-manager.users.jungblee.programs.noctalia.package} plugins lint ${pluginSource}

        # Validate plugin.toml schema + translation coverage.
        python3 - ${pluginSource} <<'PY'
        import json, pathlib, sys, tomllib

        root = pathlib.Path(sys.argv[1])
        manifest = tomllib.loads((root / "plugin.toml").read_text(encoding="utf-8"))
        assert manifest["id"] == "jungblee/fastmail-jmap", manifest["id"]
        assert manifest["plugin_api"] == 48, manifest["plugin_api"]
        assert len(manifest.get("service", [])) == 1
        assert (root / manifest["service"][0]["entry"]).is_file()
        assert len(manifest.get("widget", [])) == 1
        assert (root / manifest["widget"][0]["entry"]).is_file()

        translations = json.loads((root / "translations/en.json").read_text(encoding="utf-8"))
        for setting in manifest.get("setting", []):
            assert "label" not in setting and "description" not in setting, setting
            assert setting["label_key"] in translations, setting["label_key"]
            if "description_key" in setting:
                assert setting["description_key"] in translations, setting["description_key"]
        PY

        # Execute behavioral Luau test suite against lib/jmap.luau.
        tmpdir=$(mktemp -d)
        cp -r ${pluginSource}/. "$tmpdir/"
        cp ${./mail-jmap-test.luau} "$tmpdir/test.luau"
        (cd "$tmpdir" && luau ./test.luau) | grep -Fqx "FASTMAIL_JMAP_LUAU_TESTS_PASSED"

        touch "$out"
      '';
}
