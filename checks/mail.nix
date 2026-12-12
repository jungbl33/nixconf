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
  syntheticHostKey = "age1rn54k0rs079pe8904pl0pyrj92g8wlwyn6pnp6nqs2yvc688j9ds09m5c6";
  syntheticRecoveryKey = "age1avu6y6cjx76j5qkauc82q8640w5rgtcaxkn6mre40th4rgyqmpjqk7jpjd";
  hasAssertionFailure =
    needle: evaluated:
    builtins.any (entry: !entry.assertion && lib.hasInfix needle entry.message) evaluated.assertions;
  liveSecretsEval = evalFastmailSecrets { };
  rejectsRecipients =
    recovery: notifyKeys:
    hasAssertionFailure "independent administrator age recovery recipient" (evalFastmailSecrets {
      enrollmentData = {
        hosts.torvalds = syntheticHostKey;
        inherit recovery;
      };
      rules = {
        "fastmail-jmap-notify.age".publicKeys = notifyKeys;
        "fastmail-jmap-mail.age".publicKeys = [ syntheticHostKey ] ++ recovery;
      };
    });
  enrollment = import ../roles/jungblee-workstation/fastmail-enrollment.nix;
  enrolledKeys = builtins.attrValues enrollment.hosts ++ enrollment.recovery;
  validKeys = [
    syntheticHostKey
    syntheticRecoveryKey
  ];
  invalidRecoveryRejected = builtins.all (key: rejectsRecipients [ key ] [ syntheticHostKey key ]) [
    syntheticHostKey
    "${syntheticHostKey}\n"
    " ${syntheticRecoveryKey}"
    "age1fake"
    "ssh-ed25519 AAAA"
  ];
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
    ++ lib.optional (rejectsRecipients [
      syntheticRecoveryKey
    ] validKeys) "fastmail-secrets-rejected-valid-keys"
    ++ lib.optional (!invalidRecoveryRejected) "fastmail-secrets-accepted-invalid-recovery"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] [ syntheticHostKey ]
    ) "fastmail-secrets-accepted-missing-recovery-key"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] (validKeys ++ [ "${syntheticHostKey}\n" ])
    ) "fastmail-secrets-accepted-extra-recipient"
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
            pkgs.age
            pkgs.jq
            pkgs.nix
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

          for key in ${lib.escapeShellArgs (validKeys ++ enrolledKeys)}; do
            age -r "$key" </dev/null >/dev/null
          done

          # Real Nix evaluation and age, with disposable identities and no privilege escalation.
          (
            export NH_FLAKE="$TMPDIR/fixture" NIX_REMOTE=dummy:// HOME="$TMPDIR"
            export HOST_NAME=fixture HOST_ENROLLED=true USER_NAME=fixture
            export AGE_IDENTITY_PATH="$TMPDIR/fixture.key"
            export NOTIFY_SECRET_PATH="$TMPDIR/notify" MAIL_SECRET_PATH="$TMPDIR/mail"
            rules="$NH_FLAKE/roles/jungblee-workstation"
            mkdir -p "$rules"
            cp ${../roles/jungblee-workstation/fastmail-agenix-rules.nix} "$rules/fastmail-agenix-rules.nix"
            notify="$rules/fastmail-jmap-notify.age"
            mail="$rules/fastmail-jmap-mail.age"
            recovery="$TMPDIR/recovery.key"
            age-keygen -pq=false -o "$AGE_IDENTITY_PATH"
            age-keygen -pq=false -o "$recovery"
            host_key=$(age-keygen -y "$AGE_IDENTITY_PATH")
            recovery_key=$(age-keygen -y "$recovery")
            enroll() {
              printf '{ hosts.fixture = "%s"; recovery = [ "%s" ]; }\n' "$1" "$2" >"$rules/fastmail-enrollment.nix"
            }
            sudo() { "$@"; }
            mv() {
              if [[ "$FAIL_MAIL_MOVE" == yes && "''${!#}" == "$mail" ]]; then
                echo "simulated second rename failure" >&2
                return 1
              fi
              command mv "$@"
            }
            export -f sudo mv
            export FAIL_MAIL_MOVE=no mail
            setup() {
              bash -euo pipefail ${../roles/jungblee-workstation/host-setup-fastmail.sh} "$@"
            }
            reject() {
              expected=$1
              shift
              if setup "$@" >attempt.log 2>&1; then
                echo "unexpected setup success $*" >&2
                exit 1
              fi
              grep -Fq -- "$expected" attempt.log || { cat attempt.log >&2; exit 1; }
            }

            enroll "$host_key" "$host_key\n"
            reject "invalid host keys" </dev/null
            enroll "$host_key" "${syntheticRecoveryKey}x"
            reject "invalid host keys" </dev/null
            enroll "$host_key" "''${recovery_key%?}$(if [[ $recovery_key == *a ]]; then echo q; else echo a; fi)"
            reject "invalid age recipient" </dev/null
            enroll "${syntheticHostKey}" "$recovery_key"
            reject "does not match" </dev/null
            enroll "$host_key" "$recovery_key"
            reject "sibling ciphertext" --notify-only --force </dev/null
            reject "sibling ciphertext" --mail-only </dev/null
            mkdir "$mail"
            reject "unsafe ciphertext destination" --force </dev/null
            rmdir "$mail"

            setup <<< $'fmu1-notify\nfmu1-mail'
            test "$(age -d -i "$AGE_IDENTITY_PATH" "$notify")" = fmu1-notify
            test "$(age -d -i "$recovery" "$mail")" = fmu1-mail
            rm "$mail"
            setup --mail-only <<<fmu1-mail
            test "$(age -d -i "$AGE_IDENTITY_PATH" "$mail")" = fmu1-mail
            reject "use --force to overwrite" --notify-only </dev/null
            reject "use --force to overwrite" --mail-only </dev/null
            cp "$mail" mail.original
            setup --force --notify-only <<<fmu1-rotated
            test "$(age -d -i "$recovery" "$notify")" = fmu1-rotated
            cmp "$mail" mail.original
            cp "$notify" notify.original
            FAIL_MAIL_MOVE=yes reject "simulated second rename failure" --force <<< $'fmu1-new\nfmu1-other'
            cmp "$notify" notify.original
            cmp "$mail" mail.original
            FAIL_MAIL_MOVE=yes reject "simulated second rename failure" --rekey
            cmp "$notify" notify.original
            cmp "$mail" mail.original
            setup --rekey
            enroll "${syntheticHostKey}" "$recovery_key"
            setup --rekey -i "$recovery"
            test "$(age -d -i "$recovery" "$notify")" = fmu1-rotated
            test "$(age -d -i "$recovery" "$mail")" = fmu1-mail
            if age -d -i "$AGE_IDENTITY_PATH" "$notify" >/dev/null 2>&1; then
              echo "removed host still decrypts the rekeyed secret" >&2
              exit 1
            fi
          )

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

          # Exercise the protocol, service and panel together in the standalone Luau runtime.
          tmpdir=$(mktemp -d)
          cp -r ${pluginSource}/. "$tmpdir/"
          cp ${./mail-jmap-json.luau} "$tmpdir/test_json.luau"
          cp ${./mail-jmap-test.luau} "$tmpdir/test.luau"
          # Supply the globals and entry points Noctalia normally installs per panel.
          {
            echo 'return function(noctalia, ui, panel)'
            echo 'local onOpen, onClose, onRowHover, onSyncClicked, onOpenAercClicked, onBackClicked'
            sed 's|require("./lib/protocol.luau")|require("./lib/protocol")|' "$tmpdir/panel.luau"
            echo 'return { open = onOpen, back = onBackClicked, openAerc = onOpenAercClicked } end'
          } > "$tmpdir/test_panel.luau"
          (cd "$tmpdir" && luau ./test.luau) | grep -Fqx "FASTMAIL_JMAP_LUAU_TESTS_PASSED"

          touch "$out"
        '';
}
