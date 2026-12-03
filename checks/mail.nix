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
      libnotifyPkgs = builtins.filter (pkg: (pkg.pname or null) == "libnotify") home.home.packages;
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
        agePkgs
        fastmailPkgs
        fastmailSetupPkgs
        flectarPkgs
        home
        host
        libnotifyPkgs
        w3mPkgs
        ;
    }
  ) workstations;

  torvaldsFlectarOut =
    if workstationPackages.torvalds.flectarPkgs == [ ] then
      null
    else
      (builtins.head workstationPackages.torvalds.flectarPkgs).outPath;

  notifyAgePath = ../roles/jungblee-workstation/fastmail-jmap-notify.age;
  mailAgePath = ../roles/jungblee-workstation/fastmail-jmap-mail.age;
  rules = import ../roles/jungblee-workstation/fastmail-agenix-rules.nix;
  notifyRuleKeys = rules."fastmail-jmap-notify.age".publicKeys or [ ];
  mailRuleKeys = rules."fastmail-jmap-mail.age".publicKeys or [ ];

  testEnrollment = {
    hosts = [ "torvalds" ];
    notifyFile = if builtins.pathExists notifyAgePath then notifyAgePath else ./mail.nix;
    mailFile = if builtins.pathExists mailAgePath then mailAgePath else ./mail.nix;
    notifyRecipients = notifyRuleKeys;
    mailRecipients = mailRuleKeys;
  };

  enrolledTorvalds =
    (torvalds.extendModules {
      modules = [
        (import ../roles/jungblee-workstation/fastmail-secrets.nix {
          userName = "jungblee";
          enrollment = testEnrollment;
        })
      ];
    }).config;

  unenrolledNeumann =
    (neumann.extendModules {
      modules = [
        (import ../roles/jungblee-workstation/fastmail-secrets.nix {
          userName = "jungblee";
          enrollment = testEnrollment;
        })
      ];
    }).config;

  missingRecoveryTorvalds =
    (torvalds.extendModules {
      modules = [
        (import ../roles/jungblee-workstation/fastmail-secrets.nix {
          userName = "jungblee";
          enrollment = testEnrollment // {
            notifyRecipients = [
              "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu"
            ];
          };
        })
      ];
    }).config;

  missingRecoveryRejected = builtins.any (
    entry:
    !entry.assertion && lib.hasInfix "independent administrator age recovery recipient" entry.message
  ) missingRecoveryTorvalds.assertions;

  duplicateKeyTorvalds =
    (torvalds.extendModules {
      modules = [
        (import ../roles/jungblee-workstation/fastmail-secrets.nix {
          userName = "jungblee";
          enrollment = testEnrollment // {
            notifyRecipients = [
              "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu"
              "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu"
            ];
          };
        })
      ];
    }).config;

  duplicateKeyRejected = builtins.any (
    entry:
    !entry.assertion && lib.hasInfix "independent administrator age recovery recipient" entry.message
  ) duplicateKeyTorvalds.assertions;

  enrolledNotifySecret = enrolledTorvalds.age.secrets.fastmail-jmap-notify or null;
  enrolledMailSecret = enrolledTorvalds.age.secrets.fastmail-jmap-mail or null;

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: ws:
      let
        inherit (ws) home;
        sysCfg = ws.host.config;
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
        !builtins.any (p: lib.hasSuffix "aerc-inline-octet-stream-images.patch" (toString p)) (
          home.programs.aerc.package.patches or [ ]
        )
      ) "${name}-aerc-octet-stream-patch-missing"
      ++ lib.optional (
        (aercOpeners."text/html" or null) != "xdg-open"
        || (aercOpeners."image/*" or null) != "xdg-open"
        || (aercOpeners."application/octet-stream" or null) != "xdg-open"
      ) "${name}-aerc-openers-incomplete"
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
        !builtins.elem "libnotify" noctaliaExtraPkgNames
      ) "${name}-noctalia-libnotify-missing"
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
    ++ lib.optional (builtins.any (pkg: (lib.getName pkg) == "host-setup-fastmail") (
      orion.config.environment.systemPackages ++ orionHome.home.packages
    )) "orion-unexpected-host-setup-fastmail"
    ++ lib.optional (
      builtins.length (builtins.filter (lib.hasPrefix "age1") notifyRuleKeys) < 2
    ) "fastmail-notify-rules-missing-host-or-recovery-key"
    ++ lib.optional (
      builtins.length (builtins.filter (lib.hasPrefix "age1") mailRuleKeys) < 2
    ) "fastmail-mail-rules-missing-host-or-recovery-key"
    ++ lib.optional (
      enrolledNotifySecret == null
      || enrolledNotifySecret.owner != "jungblee"
      || enrolledNotifySecret.group != "users"
      || enrolledNotifySecret.mode != "0400"
      || enrolledNotifySecret.path != "/run/agenix/fastmail-jmap-notify"
    ) "enrolled-torvalds-notify-secret-drifted"
    ++ lib.optional (
      enrolledMailSecret == null
      || enrolledMailSecret.owner != "jungblee"
      || enrolledMailSecret.group != "users"
      || enrolledMailSecret.mode != "0400"
      || enrolledMailSecret.path != "/run/agenix/fastmail-jmap-mail"
    ) "enrolled-torvalds-mail-secret-drifted"
    ++ lib.optional (builtins.any (
      entry: !entry.assertion
    ) enrolledTorvalds.assertions) "enrolled-torvalds-assertions-failed"
    ++ lib.optional (
      (unenrolledNeumann.age.secrets ? fastmail-jmap-notify)
      || (unenrolledNeumann.age.secrets ? fastmail-jmap-mail)
    ) "unenrolled-neumann-unexpected-fastmail-secrets"
    ++ lib.optional (!missingRecoveryRejected) "fastmail-missing-recovery-assertion-did-not-fire"
    ++ lib.optional (!duplicateKeyRejected) "fastmail-duplicate-key-assertion-did-not-fire";

  validatedNoctaliaConfig =
    torvalds.config.home-manager.users.jungblee.xdg.configFile."noctalia/config.toml".source;
  torvaldsFastmailSetup = builtins.head workstationPackages.torvalds.fastmailSetupPkgs;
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
        grep -q '^[[:space:]]*# host-setup: ' "$fastmail_setup"
        "$fastmail_setup" --help >/dev/null
        if "$fastmail_setup" --bogus-flag >/dev/null 2>&1; then
          echo "host-setup-fastmail accepted --bogus-flag" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
        if "$fastmail_setup" --notify-only --mail-only >/dev/null 2>&1; then
          echo "host-setup-fastmail accepted mutually exclusive token scopes" >&2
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
        assert manifest.get("dependencies") == ["notify-send"], manifest.get("dependencies")

        settings = {entry["key"]: entry for entry in manifest.get("setting", [])}
        assert "token_file" in settings, settings.keys()
        assert settings["token_file"]["default"] == "/run/agenix/fastmail-jmap-notify", settings["token_file"]
        PY

        # Execute behavioral Luau test suite against lib/jmap.luau.
        tmpdir=$(mktemp -d)
        cp -r ${pluginSource}/. "$tmpdir/"
        cp ${./mail-jmap-test.luau} "$tmpdir/test.luau"
        (cd "$tmpdir" && luau ./test.luau) | grep -Fqx "FASTMAIL_JMAP_LUAU_TESTS_PASSED"

        touch "$out"
      '';
}
