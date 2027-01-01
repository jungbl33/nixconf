{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
}:
let
  pluginId = "jungbl33/jmap-mail-notifier";
  pluginSubdir = "jmap-mail-notifier";
  package = name: lib.findFirst (pkg: lib.getName pkg == name) null;
  workstations = lib.mapAttrs (
    _: host:
    let
      home = host.config.hjem.users.jungblee;
      systemPackages = host.config.environment.systemPackages;
      sources = home.programs.noctalia.settings.plugins.source or [ ];
      jmapSource = lib.findFirst (src: (src.name or null) == "jmap-mail") null sources;
    in
    {
      inherit home sources jmapSource;
      aerc = package "aerc" home.packages;
      opener = package "aerc-open-mail" home.packages;
      setup = package "host-setup-jmap-mail" systemPackages;
      ageKey = package "host-setup-age-key" systemPackages;
      secrets = host.config.age.secrets;
    }
  ) { inherit neumann torvalds turing; };
  workstation = workstations.torvalds;

  evalMailSecrets =
    extraArgs:
    (import ../roles/jungblee-workstation/jmap-mail-secrets.nix (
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
  hasAssertionFailure = evaluated: builtins.any (entry: !entry.assertion) evaluated.assertions;
  rejectsRecipients =
    recovery: notifyKeys: mailKeys:
    hasAssertionFailure (evalMailSecrets {
      enrollmentData = {
        hosts.torvalds = syntheticHostKey;
        inherit recovery;
      };
      rules = {
        "jmap-mail-notify.age".publicKeys = notifyKeys;
        "jmap-mail.age".publicKeys = mailKeys;
      };
    });
  enrollment = import ../roles/jungblee-workstation/jmap-mail-enrollment.nix;
  enrolledKeys = builtins.attrValues enrollment.hosts ++ enrollment.recovery;
  validKeys = [
    syntheticHostKey
    syntheticRecoveryKey
  ];
  keysWithExtraRecipient = validKeys ++ [
    "age1qga4y57av5klc60z6wtftynyf4uchj9jk6zxljrml8zqvc52hv8q36z4lp"
  ];
  invalidRecoveryRejected =
    builtins.all (key: rejectsRecipients [ key ] [ syntheticHostKey key ] [ syntheticHostKey key ])
      [
        syntheticHostKey
        "${syntheticHostKey}\n"
        " ${syntheticRecoveryKey}"
        "age1fake"
        "age1pq1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq"
        "ssh-ed25519 AAAA"
      ];
  acceptsPair =
    notifyFile: mailFile:
    !(hasAssertionFailure (evalMailSecrets {
      inherit notifyFile mailFile;
    }));
  missingFile = ./nonexistent-jmap-mail.age;

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: ws:
      let
        inherit (ws) home sources jmapSource;
        settings = home.programs.noctalia.settings.plugin_settings.${pluginId};
        expectedBuiltinSources = [
          {
            name = "official";
            kind = "git";
            location = "https://github.com/noctalia-dev/official-plugins";
            enabled = true;
          }
          {
            name = "community";
            kind = "git";
            location = "https://github.com/noctalia-dev/community-plugins";
            enabled = true;
          }
        ];
        expectedJmapSource = {
          name = "jmap-mail";
          kind = "path";
          location = workstation.jmapSource.location or "";
          enabled = true;
        };
        legacyDataFiles = builtins.any (rel: builtins.hasAttr rel home.xdg.data.files) [
          "noctalia/plugins/jmap-mail-notifier"
          "noctalia/plugins/jungbl33-jmap-mail-notifier"
        ];
        enrolled =
          builtins.hasAttr name enrollment.hosts
          && builtins.pathExists ../roles/jungblee-workstation/jmap-mail-notify.age
          && builtins.pathExists ../roles/jungblee-workstation/jmap-mail.age;
        secretMatches =
          token:
          let
            secret = ws.secrets.${token} or null;
          in
          if !enrolled then
            secret == null
          else
            secret != null
            && secret.owner == "jungblee"
            && secret.mode == "0400"
            && secret.path == "/run/agenix/${token}"
            && baseNameOf secret.file == "${token}.age";
      in
      lib.optional (ws.opener == null) "${name}-aerc-open-mail-missing"
      ++ lib.optional (ws.setup == null) "${name}-host-setup-jmap-mail-missing"
      ++ lib.optional (ws.ageKey == null) "${name}-host-setup-age-key-missing"
      ++ lib.optional (!(ws.aerc != null && home.programs.noctalia.enable)) "${name}-mail-disabled"
      ++ lib.optional ((settings.api_token or "") != "") "${name}-mail-plaintext-token"
      ++ lib.optional (
        !(secretMatches "jmap-mail-notify" && secretMatches "jmap-mail")
      ) "${name}-jmap-mail-secret-enrollment-or-permissions"
      # Keep Noctalia's built-in git sources first and append the pinned path source.
      ++ lib.optional (
        jmapSource == null
        || (jmapSource.location or "") == ""
        || lib.take 2 sources != expectedBuiltinSources
        || !(builtins.elem expectedJmapSource (lib.drop 2 sources))
        || legacyDataFiles
      ) "${name}-noctalia-plugin-source"
    ) workstations
  );

  failures =
    workstationFailures
    ++ lib.optional (rejectsRecipients [
      syntheticRecoveryKey
    ] validKeys validKeys) "jmap-mail-secrets-rejected-valid-keys"
    ++ lib.optional (!invalidRecoveryRejected) "jmap-mail-secrets-accepted-invalid-recovery"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] [ syntheticHostKey ] validKeys
    ) "jmap-mail-secrets-accepted-missing-notify-recovery-key"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] validKeys [ syntheticHostKey ]
    ) "jmap-mail-secrets-accepted-missing-mail-recovery-key"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] keysWithExtraRecipient validKeys
    ) "jmap-mail-secrets-accepted-extra-notify-recipient"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] validKeys keysWithExtraRecipient
    ) "jmap-mail-secrets-accepted-extra-mail-recipient"
    ++ lib.optional (!acceptsPair missingFile missingFile) "jmap-mail-secrets-blocked-bootstrap"
    ++ lib.optional (acceptsPair ./mail.nix missingFile) "jmap-mail-secrets-accepted-half-provisioned-age-pair"
    ++ lib.optional (
      acceptsPair ./. ./mail.nix || acceptsPair ./. ./.
    ) "jmap-mail-secrets-accepted-directory";

  # Check the actual Hjem files, including the serialized command lines.
  clientConfigs = lib.mapAttrs (
    _: ws:
    let
      inherit (ws) home;
    in
    {
      aerc = home.xdg.config.files."aerc/aerc.conf".source;
      accounts = home.xdg.config.files."aerc/accounts.conf".source;
      noctalia = home.xdg.config.files."noctalia/config.toml".source;
      opener = lib.getExe ws.opener;
      openerPath = "/etc/profiles/per-user/${home.user}/bin/aerc-open-mail";
    }
  ) workstations;
  noctalia = lib.getExe workstation.home.programs.noctalia.package;

  ageKeyShim = pkgs.writeShellScript "host-setup-age-key-shim" ''
    set -euo pipefail
    export KEY_PATH="$AGE_IDENTITY_PATH"
    export KEY_DIR="$(dirname "$AGE_IDENTITY_PATH")"
    exec bash -euo pipefail ${../profiles/host-setup-age-key.sh} "$@"
  '';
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
            pkgs.python3
            pkgs.util-linux
          ];
        }
        ''
          for accounts_file in ${
            lib.escapeShellArgs (
              map (ws: "${ws.home.xdg.config.files."aerc/accounts.conf".source}") (
                builtins.attrValues workstations
              )
            )
          }; do
            if grep -Eq 'app_|API_|fmu1-' "$accounts_file"; then
              echo "plaintext credential leaked into aerc/accounts.conf: $accounts_file" >&2
              exit 1
            fi
          done
          mail_setup=${lib.escapeShellArg (lib.getExe workstation.setup)}
          for bad_args in "--bogus-flag" "--notify-only --mail-only" "--rekey --force"; do
            if "$mail_setup" $bad_args >/dev/null 2>&1; then
              echo "host-setup-jmap-mail accepted $bad_args" >&2
              exit 1
            else
              rc=$?
              test "$rc" -eq 2
            fi
          done
          if "$mail_setup" --rekey -i "" >/dev/null 2>&1; then
            echo "host-setup-jmap-mail accepted empty -i value" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 2
          fi
          if HOME="$TMPDIR/mail-home" NH_FLAKE="$TMPDIR/missing" "$mail_setup" --status >"$TMPDIR/mail-status.out" 2>&1; then
            echo "host-setup-jmap-mail --status succeeded without tokens" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 1
          fi
          grep -Fq 'repo enrollment: unknown' "$TMPDIR/mail-status.out"
          grep -Fq 'set NH_FLAKE to your nixconf checkout' "$TMPDIR/mail-status.out"

          for key in ${lib.escapeShellArgs enrolledKeys}; do
            age -r "$key" </dev/null >/dev/null
          done

          # Real Nix evaluation and age, with disposable identities and no privilege escalation.
          (
            export NH_FLAKE="$TMPDIR/fixture" NIX_REMOTE=dummy:// HOME="$TMPDIR"
            export HOST_NAME=fixture HOST_ENROLLED=true USER_NAME=fixture
            export JMAP_MAIL_POLICY_NIX=${../roles/jungblee-workstation/jmap-mail-policy.nix}
            export AGE_IDENTITY_PATH="$TMPDIR/fixture.key"
            export NOTIFY_SECRET_PATH="$TMPDIR/notify" MAIL_SECRET_PATH="$TMPDIR/mail"
            export HOST_SETUP_AGE_KEY_BIN=${ageKeyShim}
            rules="$NH_FLAKE/roles/jungblee-workstation"
            mkdir -p "$rules"
            cp "$JMAP_MAIL_POLICY_NIX" "$rules/jmap-mail-policy.nix"
            cp ${../roles/jungblee-workstation/jmap-mail-agenix-rules.nix} "$rules/jmap-mail-agenix-rules.nix"
            notify="$rules/jmap-mail-notify.age"
            mail="$rules/jmap-mail.age"
            recovery="$TMPDIR/recovery.key"
            age-keygen -pq=false -o "$AGE_IDENTITY_PATH"
            age-keygen -pq=false -o "$recovery"
            host_key=$(age-keygen -y "$AGE_IDENTITY_PATH")
            recovery_key=$(age-keygen -y "$recovery")
            enroll() {
              printf '{ hosts.fixture = "%s"; recovery = [ "%s" ]; }\n' "$1" "$2" >"$rules/jmap-mail-enrollment.nix"
            }
            sudo() { "$@"; }
            mv() {
              if [[ "$FAIL_MAIL_MOVE" == yes && "''${!#}" == "$mail" ]]; then
                echo "simulated second rename failure" >&2
                return 1
              fi
              command mv "$@" || return $?
              if [[ "''${COMPETE_ON_NOTIFY:-}" == yes && "''${!#}" == "$notify" ]]; then
                # A second rotation may start while the first still owns its backups.
                bash -euo pipefail "$0" --force --mail-only <<<app_rival >rival.log 2>&1 || true
              fi
              if [[ -n "''${TERM_AFTER_NOTIFY_ONCE:-}" && -f "$TERM_AFTER_NOTIFY_ONCE" && "''${!#}" == "$notify" ]]; then
                rm -f "$TERM_AFTER_NOTIFY_ONCE"
                kill -TERM "$BASHPID"
              fi
            }
            export -f sudo mv
            export FAIL_MAIL_MOVE=no TERM_AFTER_NOTIFY_ONCE="" mail notify
            setup() {
              bash -euo pipefail ${../roles/jungblee-workstation/host-setup-jmap-mail.sh} "$@"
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
            # A rule for either credential can invalidate the whole recipient set.
            mv "$rules/jmap-mail-agenix-rules.nix" "$rules/correct-rules.nix"
            printf '(import ./correct-rules.nix) // { "jmap-mail.age".publicKeys = [ "%s" ]; }\n' \
              "$host_key" > "$rules/jmap-mail-agenix-rules.nix"
            reject "both JMAP mail recipient lists" </dev/null
            mv "$rules/correct-rules.nix" "$rules/jmap-mail-agenix-rules.nix"
            # Delegated host-setup-age-key must reject a symlinked identity directory.
            mkdir "$TMPDIR/real-keydir"
            ln -s "$TMPDIR/real-keydir" "$TMPDIR/sym-keydir"
            AGE_IDENTITY_PATH="$TMPDIR/sym-keydir/host.key" reject "is a symlink" </dev/null
            reject "sibling ciphertext" --notify-only --force </dev/null
            reject "sibling ciphertext" --mail-only </dev/null
            mkdir "$mail"
            reject "unsafe ciphertext destination" --force </dev/null
            rmdir "$mail"

            setup <<< $'app_notify\napp_mail'
            test "$(age -d -i "$AGE_IDENTITY_PATH" "$notify")" = app_notify
            test "$(age -d -i "$recovery" "$mail")" = app_mail
            rm "$mail"
            setup --mail-only <<<app_mail
            test "$(age -d -i "$AGE_IDENTITY_PATH" "$mail")" = app_mail
            reject "use --force to overwrite" --notify-only </dev/null
            reject "use --force to overwrite" --mail-only </dev/null
            cp "$mail" mail.original
            COMPETE_ON_NOTIFY=yes setup --force --notify-only <<<app_rotated
            grep -Fq 'another setup' rival.log
            test "$(age -d -i "$recovery" "$notify")" = app_rotated
            cmp "$mail" mail.original
            cp "$notify" notify.original
            # Neither a missing second answer nor a decryption failure may
            # publish an encrypted empty credential or replace the first file.
            reject "empty credential" --force <<<app_uncommitted
            cmp "$notify" notify.original
            cmp "$mail" mail.original
            printf 'invalid ciphertext' > "$mail"
            if setup --rekey >attempt.log 2>&1; then
              echo "rekey succeeded with an invalid second ciphertext" >&2
              exit 1
            fi
            cmp "$notify" notify.original
            test "$(cat "$mail")" = 'invalid ciphertext'
            cp mail.original "$mail"
            FAIL_MAIL_MOVE=yes reject "simulated second rename failure" --force <<< $'app_new\napp_other'
            cmp "$notify" notify.original
            cmp "$mail" mail.original

            # SIGTERM between the first and second rename must restore the first target
            # and clean up temporary/backup files rather than leaving an inconsistent pair.
            term_flag="$TMPDIR/term-once"
            touch "$term_flag"
            term_rc=0
            TERM_AFTER_NOTIFY_ONCE="$term_flag" setup --force <<< $'app_term1\napp_term2' >term.log 2>&1 || term_rc=$?
            test "$term_rc" -eq 143
            cmp "$notify" notify.original
            cmp "$mail" mail.original
            test -z "$(find "$rules" -maxdepth 1 \( -name '*.backup.*' -o -name '.jmap-mail*' \))"

            # --status must fail closed on contradictory build/repo/runtime states.
            printf 'runtime-notify' > "$NOTIFY_SECRET_PATH"
            printf 'runtime-mail' > "$MAIL_SECRET_PATH"
            setup --status >/dev/null
            HOST_ENROLLED=false reject "so this build enrolls fixture" --status
            rm "$NOTIFY_SECRET_PATH"
            reject "to decrypt both credentials" --status
            printf 'runtime-notify' > "$NOTIFY_SECRET_PATH"
            rm "$MAIL_SECRET_PATH"
            mkdir "$MAIL_SECRET_PATH"
            reject "to decrypt both credentials" --status
            rmdir "$MAIL_SECRET_PATH"
            printf 'runtime-mail' > "$TMPDIR/mail-generation"
            ln -s "$TMPDIR/mail-generation" "$MAIL_SECRET_PATH"
            setup --status >/dev/null
            mv "$mail" "$mail.saved"
            reject "encrypt missing credentials" --status
            ln -s "$mail.saved" "$mail"
            reject "unsafe ciphertext" --status
            rm "$mail"
            mv "$mail.saved" "$mail"
            printf '{ hosts.other = "%s"; recovery = [ "%s" ]; }\n' "${syntheticHostKey}" "$recovery_key" >"$rules/jmap-mail-enrollment.nix"
            reject "add 'fixture = \"age1...\";'" --status
            enroll "$host_key" "$recovery_key"

            cp "$mail" "$mail.saved"
            : > "$mail"
            reject "empty ciphertext" --status
            reject "cannot be rekeyed" --rekey
            mv "$mail.saved" "$mail"

            setup --rekey
            new_host="$TMPDIR/new-host.key"
            age-keygen -pq=false -o "$new_host"
            new_host_key=$(age-keygen -y "$new_host")
            enroll "$new_host_key" "$recovery_key"
            setup --rekey -i "$recovery"
            test "$(age -d -i "$new_host" "$notify")" = app_rotated
            test "$(age -d -i "$new_host" "$mail")" = app_mail
            test "$(age -d -i "$recovery" "$notify")" = app_rotated
            test "$(age -d -i "$recovery" "$mail")" = app_mail
            if age -d -i "$AGE_IDENTITY_PATH" "$notify" >/dev/null 2>&1; then
              echo "removed host still decrypts the rekeyed notify secret" >&2
              exit 1
            fi
            if age -d -i "$AGE_IDENTITY_PATH" "$mail" >/dev/null 2>&1; then
              echo "removed host still decrypts the rekeyed mail secret" >&2
              exit 1
            fi
          )

          # Lint the pinned path source's plugin subdir and validate the rendered
          # configs without any XDG_DATA_HOME local plugin links.
          export XDG_DATA_HOME="$TMPDIR/empty-data"
          mkdir -p "$XDG_DATA_HOME"
          ${noctalia} plugins lint ${lib.escapeShellArg "${workstation.jmapSource.location}/${pluginSubdir}"}

          python3 - ${noctalia} ${lib.escapeShellArg (builtins.toJSON clientConfigs)} <<'PY'
          import configparser, fnmatch, json, os, pathlib, shlex, subprocess, sys, tomllib

          def read_ini(path):
              cp = configparser.ConfigParser(interpolation=None, default_section="___NO_DEFAULT___")
              cp.read(path, encoding="utf-8")
              return cp

          plugin = "${pluginId}"
          plugin_subdir = "${pluginSubdir}"
          for host, files in json.loads(sys.argv[2]).items():
              config = read_ini(files["aerc"])
              assert config["general"].getboolean("unsafe-accounts-conf"), host
              filters = config["filters"]
              for mime in ("image/png", "image/jpeg", "image/gif", "application/octet-stream"):
                  assert not any(fnmatch.fnmatchcase(mime, key) for key in filters), (host, mime)
              html = subprocess.run(shlex.split(filters["text/html"]), check=True, text=True,
                                    input="<p>Preview <em>mail</em></p>", capture_output=True, timeout=5)
              assert "Preview mail" in html.stdout, (host, html.stdout)

              account = read_ini(files["accounts"])["Mail"]
              assert account["source"] == "jmap://me%40jungbl33.com@mx.jungbl33.com/jmap/session", host
              assert account["outgoing"] == "jmap://", host
              cred = shlex.split(account["source-cred-cmd"])
              assert cred == ["${lib.getExe' pkgs.coreutils "cat"}", "/run/agenix/jmap-mail"], host

              path = files["noctalia"]
              result = subprocess.run([sys.argv[1], "config", "validate", path], text=True, capture_output=True)
              # Unknown keys or an undiscovered plugin are warnings and exit 0.
              output = result.stdout + result.stderr
              assert result.returncode == 0 and f"plugin_settings.{plugin}" not in output, (host, output)
              cfg = tomllib.loads(pathlib.Path(path).read_text())
              assert plugin in cfg["plugins"]["enabled"], host
              sources = cfg["plugins"]["source"]
              assert [s["name"] for s in sources[:2]] == ["official", "community"], (host, sources)
              jmap_sources = [s for s in sources[2:] if s["name"] == "jmap-mail"]
              assert len(jmap_sources) == 1, (host, sources)
              jmap_entry = jmap_sources[0]
              jmap_root = pathlib.Path(jmap_entry["location"])
              assert jmap_entry["kind"] == "path" and jmap_entry["enabled"] is True, (host, jmap_entry)
              assert (jmap_root / "catalog.toml").is_file(), (host, jmap_root)
              manifest = tomllib.loads((jmap_root / plugin_subdir / "plugin.toml").read_text())
              assert manifest["id"] == plugin, (host, manifest)
              settings = cfg["plugin_settings"][plugin]
              assert settings["session_url"] == "https://mx.jungbl33.com/jmap/session", host
              assert settings["auth_mode"] == "basic", host
              assert settings["username"] == "me@jungbl33.com", host
              assert settings["token_file"] == "/run/agenix/jmap-mail-notify", host
              assert os.access(files["opener"], os.X_OK), host
              assert shlex.split(settings["open_command"]) == [files["openerPath"]], host
              assert shlex.split(settings["open_message_command"]) == [files["openerPath"], "--", "{id}"], host
          PY

          python3 ${./test-aerc-open-mail.py} \
            ${lib.getExe workstation.opener} \
            ${pkgs.runtimeShell} \
            ${lib.getExe workstation.aerc}

          touch "$out"
        '';
}
