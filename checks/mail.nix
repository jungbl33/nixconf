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
  pluginSource =
    torvalds.config.home-manager.users.jungblee.xdg.dataFile."noctalia/plugins/jmap-mail".source;

  workstationPackages = lib.mapAttrs (
    name: host:
    let
      home = host.config.home-manager.users.jungblee;
      aercOpenMailPkgs = builtins.filter (pkg: (lib.getName pkg) == "aerc-open-mail") home.home.packages;
      w3mPkgs = builtins.filter (pkg: (pkg.pname or null) == "w3m") home.home.packages;
      fastmailSetupPkgs = builtins.filter (
        pkg: (lib.getName pkg) == "host-setup-fastmail"
      ) host.config.environment.systemPackages;
      ageKeySetupPkgs = builtins.filter (
        pkg: (lib.getName pkg) == "host-setup-age-key"
      ) host.config.environment.systemPackages;
    in
    {
      inherit
        aercOpenMailPkgs
        ageKeySetupPkgs
        fastmailSetupPkgs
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
  rejectsRecipients =
    recovery: notifyKeys: mailKeys:
    hasAssertionFailure "independent administrator age recovery recipient" (evalFastmailSecrets {
      enrollmentData = {
        hosts.torvalds = syntheticHostKey;
        inherit recovery;
      };
      rules = {
        "fastmail-jmap-notify.age".publicKeys = notifyKeys;
        "fastmail-jmap-mail.age".publicKeys = mailKeys;
      };
    });
  enrollment = import ../roles/jungblee-workstation/fastmail-enrollment.nix;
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
        accountsConf = home.home.file."${home.xdg.configHome}/aerc/accounts.conf".text or "";
        aercFilters = home.programs.aerc.extraConfig.filters or { };
        noctaliaSettings = home.programs.noctalia.settings or { };
        noctaliaExtraPkgNames = map (pkg: pkg.pname or (lib.getName pkg)) (
          home.programs.noctalia.extraPackages or [ ]
        );
        jmapPluginSettings = noctaliaSettings.plugin_settings."jungbl33/jmap-mail" or { };
        pluginEntry = home.xdg.dataFile."noctalia/plugins/jmap-mail" or null;
      in
      lib.optional (ws.aercOpenMailPkgs == [ ]) "${name}-aerc-open-mail-missing"
      ++ lib.optional (ws.fastmailSetupPkgs == [ ]) "${name}-host-setup-fastmail-missing"
      ++ lib.optional (ws.ageKeySetupPkgs == [ ]) "${name}-host-setup-age-key-missing"
      ++ lib.optional (ws.w3mPkgs == [ ]) "${name}-w3m-missing"
      ++ lib.optional (!(home.programs.aerc.enable or false)) "${name}-aerc-disabled"
      ++ lib.optional (
        !lib.hasInfix "/bin/w3m " (aercFilters."text/html" or "")
      ) "${name}-aerc-html-filter-missing"
      ++ lib.optional (
        builtins.hasAttr "image/*" aercFilters || builtins.hasAttr "application/octet-stream" aercFilters
      ) "${name}-aerc-image-filter-overrides-vaxis"
      ++ lib.optional (lib.hasInfix "fmu1-" accountsConf) "${name}-aerc-plaintext-token-detected"
      ++ lib.optional (
        !builtins.elem "jungbl33/jmap-mail" (noctaliaSettings.plugins.enabled or [ ])
      ) "${name}-noctalia-plugin-not-enabled"
      ++ lib.optional (
        (jmapPluginSettings.session_url or null) != "https://api.fastmail.com/jmap/session"
        || (jmapPluginSettings.token_file or null) != "/run/agenix/fastmail-jmap-notify"
        || (jmapPluginSettings.open_command or null) != "aerc-open-mail -- {id}"
      ) "${name}-noctalia-jmap-plugin-settings-drifted"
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
    ++ lib.optional (rejectsRecipients [
      syntheticRecoveryKey
    ] validKeys validKeys) "fastmail-secrets-rejected-valid-keys"
    ++ lib.optional (!invalidRecoveryRejected) "fastmail-secrets-accepted-invalid-recovery"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] [ syntheticHostKey ] validKeys
    ) "fastmail-secrets-accepted-missing-notify-recovery-key"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] validKeys [ syntheticHostKey ]
    ) "fastmail-secrets-accepted-missing-mail-recovery-key"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] keysWithExtraRecipient validKeys
    ) "fastmail-secrets-accepted-extra-notify-recipient"
    ++ lib.optional (
      !rejectsRecipients [ syntheticRecoveryKey ] validKeys keysWithExtraRecipient
    ) "fastmail-secrets-accepted-extra-mail-recipient"
    ++ lib.optional (!halfProvisionedRejected) "fastmail-secrets-accepted-half-provisioned-age-pair";

  aercConfFiles = lib.mapAttrs (
    name: ws:
    pkgs.writeText "${name}-aerc.conf" (
      ws.home.home.file."${ws.home.xdg.configHome}/aerc/aerc.conf".text or ""
    )
  ) workstationPackages;

  accountsConfFiles = lib.mapAttrs (
    name: ws:
    pkgs.writeText "${name}-aerc-accounts.conf" (
      ws.home.home.file."${ws.home.xdg.configHome}/aerc/accounts.conf".text or ""
    )
  ) workstationPackages;

  validatedNoctaliaConfig =
    torvalds.config.home-manager.users.jungblee.xdg.configFile."noctalia/config.toml".source;
  torvaldsFastmailSetup = builtins.head workstationPackages.torvalds.fastmailSetupPkgs;
  torvaldsAercOpenMail = builtins.head workstationPackages.torvalds.aercOpenMailPkgs;
  torvaldsAerc = workstationPackages.torvalds.home.programs.aerc.package;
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

          for key in ${lib.escapeShellArgs (keysWithExtraRecipient ++ enrolledKeys)}; do
            age -r "$key" </dev/null >/dev/null
          done

          # Real Nix evaluation and age, with disposable identities and no privilege escalation.
          (
            export NH_FLAKE="$TMPDIR/fixture" NIX_REMOTE=dummy:// HOME="$TMPDIR"
            export HOST_NAME=fixture HOST_ENROLLED=true USER_NAME=fixture
            export FASTMAIL_POLICY_NIX=${../roles/jungblee-workstation/fastmail-policy.nix}
            export AGE_IDENTITY_PATH="$TMPDIR/fixture.key"
            export NOTIFY_SECRET_PATH="$TMPDIR/notify" MAIL_SECRET_PATH="$TMPDIR/mail"
            export HOST_SETUP_AGE_KEY_BIN=${ageKeyShim}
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
              command mv "$@" || return $?
              if [[ -n "''${TERM_AFTER_NOTIFY_ONCE:-}" && -f "$TERM_AFTER_NOTIFY_ONCE" && "''${!#}" == "$notify" ]]; then
                rm -f "$TERM_AFTER_NOTIFY_ONCE"
                kill -TERM "$BASHPID"
              fi
            }
            export -f sudo mv
            export FAIL_MAIL_MOVE=no TERM_AFTER_NOTIFY_ONCE="" mail notify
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
            # Delegated host-setup-age-key must reject a symlinked identity directory.
            mkdir "$TMPDIR/real-keydir"
            ln -s "$TMPDIR/real-keydir" "$TMPDIR/sym-keydir"
            AGE_IDENTITY_PATH="$TMPDIR/sym-keydir/host.key" reject "is a symlink" </dev/null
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

            # SIGTERM between the first and second rename must restore the first target
            # and clean up temporary/backup files rather than leaving an inconsistent pair.
            term_flag="$TMPDIR/term-once"
            touch "$term_flag"
            term_rc=0
            TERM_AFTER_NOTIFY_ONCE="$term_flag" setup --force <<< $'fmu1-term1\nfmu1-term2' >term.log 2>&1 || term_rc=$?
            test "$term_rc" -eq 143
            cmp "$notify" notify.original
            cmp "$mail" mail.original
            test -z "$(find "$rules" -maxdepth 1 \( -name '*.backup.*' -o -name '.fastmail-jmap-*' \))"

            # --status must fail closed on contradictory build/repo/runtime states.
            printf 'runtime-notify' > "$NOTIFY_SECRET_PATH"
            printf 'runtime-mail' > "$MAIL_SECRET_PATH"
            setup --status >/dev/null
            HOST_ENROLLED=false reject "so this build enrolls fixture" --status
            rm "$NOTIFY_SECRET_PATH"
            reject "to decrypt both tokens" --status
            printf 'runtime-notify' > "$NOTIFY_SECRET_PATH"
            rm "$MAIL_SECRET_PATH"
            reject "to decrypt both tokens" --status
            printf 'runtime-mail' > "$MAIL_SECRET_PATH"
            mv "$mail" "$mail.saved"
            reject "encrypt both tokens" --status
            mv "$mail.saved" "$mail"
            printf '{ hosts.other = "%s"; recovery = [ "%s" ]; }\n' "${syntheticHostKey}" "$recovery_key" >"$rules/fastmail-enrollment.nix"
            reject "add 'fixture = \"age1...\";'" --status
            enroll "$host_key" "$recovery_key"

            # Empty ciphertext with --rekey must fail without suggesting --rekey --force.
            cp "$mail" "$mail.saved"
            : > "$mail"
            reject "cannot be rekeyed" --rekey
            if grep -Fq -- "--rekey --force" attempt.log; then
              echo "contradictory --rekey --force guidance emitted" >&2
              exit 1
            fi
            mv "$mail.saved" "$mail"

            setup --rekey
            new_host="$TMPDIR/new-host.key"
            age-keygen -pq=false -o "$new_host"
            new_host_key=$(age-keygen -y "$new_host")
            enroll "$new_host_key" "$recovery_key"
            setup --rekey -i "$recovery"
            test "$(age -d -i "$new_host" "$notify")" = fmu1-rotated
            test "$(age -d -i "$new_host" "$mail")" = fmu1-mail
            test "$(age -d -i "$recovery" "$notify")" = fmu1-rotated
            test "$(age -d -i "$recovery" "$mail")" = fmu1-mail
            if age -d -i "$AGE_IDENTITY_PATH" "$notify" >/dev/null 2>&1; then
              echo "removed host still decrypts the rekeyed notify secret" >&2
              exit 1
            fi
            if age -d -i "$AGE_IDENTITY_PATH" "$mail" >/dev/null 2>&1; then
              echo "removed host still decrypts the rekeyed mail secret" >&2
              exit 1
            fi
          )

          # Parse aerc.conf and [Fastmail] in each workstation's accounts.conf without DEFAULT inheritance.
          python3 - \
            ${lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: toString) aercConfFiles))} \
            ${lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: toString) accountsConfFiles))} <<'PY'
          import configparser, json, os, pathlib, shlex, sys

          for host, conf_path in json.loads(sys.argv[1]).items():
              cp = configparser.ConfigParser(interpolation=None, default_section="___NO_DEFAULT___")
              cp.read(conf_path, encoding="utf-8")
              assert cp.has_section("general"), (host, cp.sections())
              assert cp["general"]["unsafe-accounts-conf"] == "true", (host, dict(cp["general"]))

          for host, conf_path in json.loads(sys.argv[2]).items():
              cp = configparser.ConfigParser(interpolation=None, default_section="___NO_DEFAULT___")
              cp.read(conf_path, encoding="utf-8")
              assert cp.has_section("Fastmail"), (host, cp.sections())
              sect = cp["Fastmail"]
              assert sect["source"] == "jmap+oauthbearer://me%40jungbl33.com@api.fastmail.com/jmap/session", (host, sect["source"])
              cred_argv = shlex.split(sect["source-cred-cmd"])
              assert len(cred_argv) == 2 and cred_argv[1] == "/run/agenix/fastmail-jmap-mail", (host, cred_argv)
              cat_path = pathlib.Path(cred_argv[0])
              assert cat_path.is_absolute() and str(cat_path).startswith("/nix/store/") and cat_path.name == "cat" and os.access(cat_path, os.X_OK), (host, cred_argv)
              assert sect["outgoing"] == "jmap://", (host, sect["outgoing"])
          PY

          # Lint the local Noctalia plugin manifest, translations, and Luau entries.
          ${lib.getExe torvalds.config.home-manager.users.jungblee.programs.noctalia.package} plugins lint ${pluginSource}

          # Validate Noctalia's build-time config and Nix-coupled manifest keys.
          python3 - ${validatedNoctaliaConfig} ${pluginSource} <<'PY'
          import pathlib, sys, tomllib

          noctalia_cfg = tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
          assert "jungbl33/jmap-mail" in noctalia_cfg.get("plugins", {}).get("enabled", []), noctalia_cfg.get("plugins")

          plugin_cfg = noctalia_cfg.get("plugin_settings", {}).get("jungbl33/jmap-mail", {})
          assert plugin_cfg.get("session_url") == "https://api.fastmail.com/jmap/session", plugin_cfg
          assert plugin_cfg.get("token_file") == "/run/agenix/fastmail-jmap-notify", plugin_cfg
          assert plugin_cfg.get("open_command") == "aerc-open-mail -- {id}", plugin_cfg

          root = pathlib.Path(sys.argv[2])
          manifest = tomllib.loads((root / "plugin.toml").read_text(encoding="utf-8"))
          assert manifest["id"] == "jungbl33/jmap-mail", manifest["id"]
          assert manifest["license"] == "BlueOak-1.0.0", manifest["license"]
          assert manifest.get("dependencies") == [], manifest.get("dependencies")

          declared_keys = {entry["key"] for entry in manifest.get("setting", [])}
          unknown_keys = set(plugin_cfg) - declared_keys
          assert not unknown_keys, f"Unknown plugin_settings keys: {sorted(unknown_keys)}"
          PY

          # Verify the local aerc-open-mail helper (CLI args + IPC routing).
          ${lib.escapeShellArg (lib.getExe torvaldsAercOpenMail)} --help >/dev/null
          python3 ${./test-aerc-open-mail.py} \
            ${lib.escapeShellArg (lib.getExe torvaldsAercOpenMail)} \
            ${lib.escapeShellArg pkgs.runtimeShell}

          # Verify the patched aerc binary exits promptly on process-group SIGHUP
          # over a real PTY (the exact teardown path Ghostty uses on window close).
          python3 - ${lib.escapeShellArg (lib.getExe torvaldsAerc)} <<'PY'
          import os, pathlib, pty, select, signal, sys, tempfile, time

          aerc_bin = sys.argv[1]
          with tempfile.TemporaryDirectory(prefix="aerc-sighup-") as tmp:
              root = pathlib.Path(tmp)
              home_dir = root / "home"
              cfg_dir = root / "config"
              run_dir = root / "runtime"
              for d in (home_dir, cfg_dir, run_dir):
                  d.mkdir(mode=0o700)
              aerc_conf = cfg_dir / "aerc.conf"
              accounts_conf = cfg_dir / "accounts.conf"
              binds_conf = cfg_dir / "binds.conf"
              aerc_conf.write_text("[general]\nunsafe-accounts-conf = true\n", encoding="utf-8")
              accounts_conf.write_text("", encoding="utf-8")
              accounts_conf.chmod(0o600)
              binds_conf.write_text("", encoding="utf-8")
              sock_path = run_dir / "aerc.sock"

              pid, master_fd = pty.fork()
              if pid == 0:
                  os.environ.update({
                      "HOME": str(home_dir),
                      "XDG_CONFIG_HOME": str(cfg_dir),
                      "XDG_CACHE_HOME": str(root / "cache"),
                      "XDG_RUNTIME_DIR": str(run_dir),
                      "TERM": "xterm-256color",
                  })
                  os.execv(aerc_bin, [aerc_bin, "-C", str(aerc_conf), "-A", str(accounts_conf), "-B", str(binds_conf)])

              try:
                  os.set_blocking(master_fd, False)
                  seen_output = bytearray()
                  responded_da1 = False
                  ready_deadline = time.monotonic() + 5.0
                  while time.monotonic() < ready_deadline:
                      r, _, _ = select.select([master_fd], [], [], 0.05)
                      if r:
                          try:
                              chunk = os.read(master_fd, 4096)
                          except OSError:
                              chunk = b""
                          if chunk:
                              seen_output.extend(chunk)
                              if not responded_da1 and b"\x1b[c" in seen_output:
                                  os.write(master_fd, b"\x1b[?62;c")
                                  responded_da1 = True
                      if sock_path.exists() and seen_output:
                          break
                      waited, status = os.waitpid(pid, os.WNOHANG)
                      if waited != 0:
                          raise AssertionError(f"aerc exited before ready: status={status} out={bytes(seen_output)!r}")
                  else:
                      raise AssertionError(f"aerc did not bind {sock_path} within 5s (out_len={len(seen_output)})")

                  os.killpg(pid, signal.SIGHUP)
                  exit_deadline = time.monotonic() + 3.0
                  status = None
                  while time.monotonic() < exit_deadline:
                      r, _, _ = select.select([master_fd], [], [], 0.05)
                      if r:
                          try:
                              os.read(master_fd, 4096)
                          except OSError:
                              pass
                      waited, st = os.waitpid(pid, os.WNOHANG)
                      if waited != 0:
                          status = st
                          break
                  assert status is not None, "aerc failed to exit after SIGHUP"
                  ok_hup = os.WIFSIGNALED(status) and os.WTERMSIG(status) == signal.SIGHUP
                  ok_zero = os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0
                  assert ok_hup or ok_zero, f"expected SIGHUP termination or exit 0, got wait status {status}"
              finally:
                  try:
                      os.close(master_fd)
                  except OSError:
                      pass
                  try:
                      waited, _ = os.waitpid(pid, os.WNOHANG)
                      if waited == 0:
                          os.killpg(pid, signal.SIGKILL)
                          os.waitpid(pid, 0)
                  except ChildProcessError:
                      pass
          PY

          touch "$out"
        '';
}
