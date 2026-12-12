{
  lib,
  neumann,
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
  pluginSource = ../home/desktop/noctalia/plugins/fastmail-jmap;

  workstationPackages = lib.mapAttrs (
    name: host:
    let
      home = host.config.home-manager.users.jungblee;
      flectarPkgs = builtins.filter (pkg: (pkg.pname or null) == "flectar-mail") home.home.packages;
      fastmailPkgs = builtins.filter (pkg: (pkg.pname or null) == "fastmail-desktop") home.home.packages;
      aercOpenMailPkgs = builtins.filter (pkg: (lib.getName pkg) == "aerc-open-mail") home.home.packages;
      w3mPkgs = builtins.filter (pkg: (pkg.pname or null) == "w3m") home.home.packages;
      fastmailSetupPkgs = builtins.filter (
        pkg: (lib.getName pkg) == "host-setup-fastmail"
      ) host.config.environment.systemPackages;
    in
    {
      inherit
        aercOpenMailPkgs
        fastmailPkgs
        fastmailSetupPkgs
        flectarPkgs
        home
        w3mPkgs
        ;
    }
  ) workstations;

  evalFastmailSecrets =
    extraArgs:
    (import ../roles/jungblee-workstation/fastmail-secrets.nix (
      {
        agenixNixosModule = { };
        userName = "jungblee";
      }
      // extraArgs
    ))
      {
        config = torvalds.config;
        inherit lib pkgs;
      };
  syntheticHostKey = "age1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq96320k";
  syntheticRecoveryKey = "age1zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz3j2r8w";
  hasAssertionFailure =
    needle: evaluated:
    builtins.any (entry: !entry.assertion && lib.hasInfix needle entry.message) evaluated.assertions;
  liveSecretsEval = evalFastmailSecrets { };
  nonAgeRecipientRejected =
    hasAssertionFailure "independent administrator age recovery recipient"
      (evalFastmailSecrets {
        enrollmentData = {
          hosts.torvalds = syntheticHostKey;
        };
        rules = {
          "fastmail-jmap-notify.age".publicKeys = [
            syntheticHostKey
            syntheticRecoveryKey
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample"
          ];
          "fastmail-jmap-mail.age".publicKeys = [
            syntheticHostKey
            syntheticRecoveryKey
          ];
        };
      });
  missingRecoveryRejected =
    hasAssertionFailure "independent administrator age recovery recipient"
      (evalFastmailSecrets {
        enrollmentData = {
          hosts.torvalds = syntheticHostKey;
        };
        rules = {
          "fastmail-jmap-notify.age".publicKeys = [ syntheticHostKey ];
          "fastmail-jmap-mail.age".publicKeys = [
            syntheticHostKey
            syntheticRecoveryKey
          ];
        };
      });
  halfProvisionedRejected =
    hasAssertionFailure "requires both fastmail-jmap-notify.age and fastmail-jmap-mail.age"
      (evalFastmailSecrets {
        notifyFile = ./mail.nix;
        mailFile = ./nonexistent-fastmail-mail.age;
      });

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: ws:
      let
        inherit (ws) home;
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
      ++ lib.optional (ws.aercOpenMailPkgs == [ ]) "${name}-aerc-open-mail-missing"
      ++ lib.optional (ws.fastmailSetupPkgs == [ ]) "${name}-host-setup-fastmail-missing"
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
    ++ lib.optional (
      !builtins.all (entry: entry.assertion) liveSecretsEval.assertions
    ) "fastmail-secrets-live-assertions-failed"
    ++ lib.optional (!nonAgeRecipientRejected) "fastmail-secrets-accepted-non-age1-recipient"
    ++ lib.optional (!missingRecoveryRejected) "fastmail-secrets-accepted-missing-recovery-key"
    ++ lib.optional (!halfProvisionedRejected) "fastmail-secrets-accepted-half-provisioned-age-pair";

  validatedNoctaliaConfig =
    torvalds.config.home-manager.users.jungblee.xdg.configFile."noctalia/config.toml".source;
  torvaldsFastmailSetup = builtins.head workstationPackages.torvalds.fastmailSetupPkgs;
  torvaldsAercOpenMail = builtins.head workstationPackages.torvalds.aercOpenMailPkgs;
in
{
  mail-contract =
    if failures != [ ] then
      throw "Mail contract failed: ${lib.concatStringsSep ", " failures}"
    else
      pkgs.runCommand "mail-contract"
        {
          nativeBuildInputs = [
            pkgs.gnugrep
            pkgs.luau
            pkgs.python3
          ];
        }
        ''
          fastmail_setup=${lib.escapeShellArg (lib.getExe torvaldsFastmailSetup)}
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
          if HOME="$TMPDIR/fastmail-home" NH_FLAKE="$TMPDIR/missing" "$fastmail_setup" --status >"$TMPDIR/fastmail-status.out" 2>&1; then
            echo "host-setup-fastmail --status succeeded without tokens" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 1
          fi
          grep -Fq 'repo enrollment: unknown' "$TMPDIR/fastmail-status.out"
          grep -Fq 'set NH_FLAKE to your nixconf checkout' "$TMPDIR/fastmail-status.out"

          # Ensure Noctalia's own build-time config validator accepted plugins.enabled.
          grep -Fq 'jungblee/fastmail-jmap' ${validatedNoctaliaConfig}

          # Lint the local Noctalia plugin manifest, translations, and Luau entries.
          ${lib.getExe torvalds.config.home-manager.users.jungblee.programs.noctalia.package} plugins lint ${pluginSource}

          # Validate Nix-coupled manifest keys (not covered by noctalia plugins lint).
          python3 - ${pluginSource} <<'PY'
          import pathlib, sys, tomllib

          root = pathlib.Path(sys.argv[1])
          manifest = tomllib.loads((root / "plugin.toml").read_text(encoding="utf-8"))
          assert manifest["id"] == "jungblee/fastmail-jmap", manifest["id"]
          assert manifest.get("dependencies") == ["aerc-open-mail"], manifest.get("dependencies")

          settings = {entry["key"]: entry for entry in manifest.get("setting", [])}
          assert "token_file" in settings, settings.keys()
          assert settings["token_file"]["default"] == "/run/agenix/fastmail-jmap-notify", settings["token_file"]
          assert settings["open_command"]["default"] == "aerc-open-mail", settings["open_command"]

          panels = {entry["id"]: entry for entry in manifest.get("panel", [])}
          assert "inbox-panel" in panels and panels["inbox-panel"]["entry"] == "panel.luau", panels
          PY

          # Verify aerc-open-mail helper (CLI args + IPC routing).
          ${lib.escapeShellArg (lib.getExe torvaldsAercOpenMail)} --help >/dev/null
          python3 ${./test-aerc-open-mail.py} ${lib.escapeShellArg (lib.getExe torvaldsAercOpenMail)} ${lib.escapeShellArg pkgs.runtimeShell}

          # Execute behavioral Luau test suite against lib/protocol.luau and lib/jmap.luau.
          tmpdir=$(mktemp -d)
          cp -r ${pluginSource}/. "$tmpdir/"
          cp ${./mail-jmap-json.luau} "$tmpdir/test_json.luau"
          cp ${./mail-jmap-test.luau} "$tmpdir/test.luau"
          (cd "$tmpdir" && luau ./test.luau) | grep -Fqx "FASTMAIL_JMAP_LUAU_TESTS_PASSED"

          touch "$out"
        '';
}
