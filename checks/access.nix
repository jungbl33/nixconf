{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  neumannHome = neumann.config.home-manager.users.jungblee;
  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  turingHome = turing.config.home-manager.users.jungblee;

  workstationClientPackages =
    home:
    lib.filter (
      package:
      builtins.elem (lib.getName package) [
        "grok-bot"
        "moonlight-qt"
      ]
      || (lib.getName package == "t3code" && (package.outputName or "out") == "desktop")
    ) home.home.packages;
  referenceWorkstationClients = workstationClientPackages torvaldsHome;
  workstationClientPaths = packages: lib.sort builtins.lessThan (map (p: p.outPath) packages);
  workstationClientsAgree =
    lib.sort builtins.lessThan (map lib.getName referenceWorkstationClients) == [
      "grok-bot"
      "moonlight-qt"
      "t3code"
    ]
    &&
      lib.all
        (
          home:
          workstationClientPaths (workstationClientPackages home)
          == workstationClientPaths referenceWorkstationClients
          && (home.xdg.configFile."mimeapps.list".enable or false)
        )
        [
          neumannHome
          torvaldsHome
          turingHome
        ];

  workstationMimeappsFiles = [
    {
      name = "neumann";
      file = neumannHome.xdg.configFile."mimeapps.list".source;
    }
    {
      name = "torvalds";
      file = torvaldsHome.xdg.configFile."mimeapps.list".source;
    }
    {
      name = "turing";
      file = turingHome.xdg.configFile."mimeapps.list".source;
    }
  ];

  ritchieRdpClient =
    name: home:
    let
      package = lib.findFirst (candidate: lib.getName candidate == "ritchie-rdp") null home.home.packages;
      remmina = lib.findFirst (
        candidate: (candidate.outPath or null) == pkgs.remmina.outPath
      ) null home.home.packages;
      desktopPackage = lib.findFirst (
        candidate: lib.getName candidate == "ritchie-rdp.desktop"
      ) null home.home.packages;
      activation = home.home.activation.seedRitchieRemminaProfile or null;
    in
    {
      inherit
        remmina
        activation
        ;
      expectedProfileDir = "${home.xdg.dataHome}/remmina";
      launcher =
        if package == null then
          throw "${name} is missing the declarative Ritchie RDP client."
        else
          lib.getExe package;
      desktopFile =
        if desktopPackage == null then
          throw "${name} is missing the declarative Ritchie desktop entry."
        else
          "${desktopPackage}/share/applications/ritchie-rdp.desktop";
    };
  ritchieRdpClients = [
    (ritchieRdpClient "neumann" neumannHome)
    (ritchieRdpClient "torvalds" torvaldsHome)
    (ritchieRdpClient "turing" turingHome)
  ];
  ritchieRdpFirst = builtins.head ritchieRdpClients;
  ritchieRdpLauncher = ritchieRdpFirst.launcher;
  ritchieRdpProfileDir = ritchieRdpFirst.expectedProfileDir;
  ritchieRdpActivationData =
    if ritchieRdpFirst.activation == null then null else ritchieRdpFirst.activation.data;
  ritchieRdpProjectionOk =
    ritchieRdpActivationData != null
    && lib.all (
      client:
      client.remmina != null
      && client.activation != null
      && client.launcher == ritchieRdpLauncher
      && client.activation.data == ritchieRdpActivationData
      && client.expectedProfileDir == ritchieRdpProfileDir
    ) ritchieRdpClients;

  fleetSystems = [
    {
      name = "neumann";
      system = neumann;
    }
    {
      name = "orion";
      system = orion;
    }
    {
      name = "torvalds";
      system = torvalds;
    }
    {
      name = "turing";
      system = turing;
    }
  ];
  tailscaleFleetFailures = lib.concatMap (
    entry:
    let
      cfg = entry.system.config;
      tailscale = cfg.services.tailscale;
      failures =
        lib.optional (tailscale.extraUpFlags != [ ]) "implicit-up-flags"
        ++ lib.optional (
          !(lib.elem tailscale.port cfg.networking.firewall.allowedUDPPorts)
          && !(lib.any (
            range: tailscale.port >= range.from && tailscale.port <= range.to
          ) cfg.networking.firewall.allowedUDPPortRanges)
        ) "transport-port-closed";
    in
    map (failure: "${entry.name}:${failure}") failures
  ) fleetSystems;

  orionAddresses = orion.config.networking.interfaces.ens3.ipv4.addresses;
  orionAddress =
    if builtins.length orionAddresses == 1 then
      (builtins.head orionAddresses).address
    else
      throw "The Orion access contract requires exactly one ens3 IPv4 address.";
  workstationSshConfigs = [
    {
      name = "neumann";
      file = pkgs.writeText "neumann-ssh-config" neumannHome.home.file.".ssh/config".text;
    }
    {
      name = "torvalds";
      file = pkgs.writeText "torvalds-ssh-config" torvaldsHome.home.file.".ssh/config".text;
    }
    {
      name = "turing";
      file = pkgs.writeText "turing-ssh-config" turingHome.home.file.".ssh/config".text;
    }
  ];
  fleetBashrcFiles = map (
    entry:
    let
      home = entry.system.config.home-manager.users.jungblee;
    in
    {
      inherit (entry) name;
      inherit (home.home) homeDirectory;
      file = home.home.file.".bashrc".source;
      sshRc = home.home.file.".ssh/rc".source;
      nu = lib.getExe home.programs.nushell.package;
    }
  ) fleetSystems;

in
{
  tailscale-fleet-contract = pkgs.runCommand "tailscale-fleet-contract" { } ''
    ${
      if tailscaleFleetFailures == [ ] then
        ""
      else
        throw "Tailscale fleet contracts failed: ${lib.concatStringsSep ", " tailscaleFleetFailures}"
    }
    touch "$out"
  '';

  orion-access-contract = pkgs.runCommand "orion-access-contract" { } ''
    ${lib.concatMapStringsSep "\n" (entry: ''
      resolved="$(${pkgs.openssh}/bin/ssh -G -F ${entry.file} orion)"
      for expected in \
        ${lib.escapeShellArg "hostname ${orionAddress}"} \
        ${lib.escapeShellArg "user jungblee"} \
        ${lib.escapeShellArg "forwardagent yes"}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" <<<"$resolved"; then
          echo "effective Orion SSH contract on ${entry.name} is missing: $expected" >&2
          exit 1
        fi
      done
    '') workstationSshConfigs}
    ${lib.getExe pkgs.python3} - ${lib.escapeShellArg (builtins.toJSON fleetBashrcFiles)} <<'PY'
    import json
    import os
    from pathlib import Path
    import pty
    import socket
    import subprocess
    import sys
    import tempfile

    def check_shell(entry, home):
        stable = home / ".ssh/auth_sock"
        stable.parent.mkdir()
        forwarded_first = home / "forwarded-1.sock"
        forwarded_second = home / "forwarded-2.sock"
        graphical = home / "graphical.sock"
        recorder = home / "nu"
        recorder.write_text('#!${pkgs.runtimeShell}\nprintf "%s\\n" "$SSH_AUTH_SOCK" > "$HOME/observed"\n')
        recorder.chmod(0o700)
        rc = home / ".bashrc"
        text = Path(entry["file"]).read_text()
        rc.write_text(text.replace(entry["homeDirectory"], str(home)).replace(entry["nu"], str(recorder)))
        ssh_rc = home / ".ssh/rc"
        ssh_rc.write_text(Path(entry["sshRc"]).read_text().replace(entry["homeDirectory"], str(home)))

        with (
            socket.socket(socket.AF_UNIX) as remote1,
            socket.socket(socket.AF_UNIX) as remote2,
            socket.socket(socket.AF_UNIX) as local,
        ):
            remote1.bind(str(forwarded_first))
            remote2.bind(str(forwarded_second))
            local.bind(str(graphical))

            # Execute the generated .ssh/rc for two sequential SSH logins so the
            # stable symlink creation and target replacement are actually exercised.
            for idx, target_sock in enumerate((forwarded_first, forwarded_second), start=1):
                rc_res = subprocess.run(
                    ["${pkgs.runtimeShell}", str(ssh_rc)],
                    env={"HOME": str(home), "PATH": os.environ["PATH"], "SSH_AUTH_SOCK": str(target_sock)},
                    capture_output=True,
                    text=True,
                    timeout=5,
                )
                assert rc_res.returncode == 0, (entry["name"], idx, rc_res.stderr)
                assert stable.is_symlink() and stable.resolve() == target_sock.resolve(), (
                    entry["name"], idx, stable.readlink() if stable.is_symlink() else None, target_sock
                )

            for agent, expected in ((forwarded_second, stable), (graphical, graphical)):
                env = dict(HOME=str(home), TERM="xterm", SSH_AUTH_SOCK=str(agent))
                if agent == forwarded_second:
                    env["SSH_CONNECTION"] = "192.0.2.1 12345 192.0.2.2 22"
                observed = home / "observed"
                observed.unlink(missing_ok=True)
                master, slave = pty.openpty()
                try:
                    # Only an interactive Bash with a terminal on both descriptors
                    # enters the trampoline. Fail if it returns to a Bash prompt.
                    os.write(master, b"exit 1\n")
                    result = subprocess.run(
                        ["${pkgs.runtimeShell}", "--noprofile", "--rcfile", str(rc), "-i"],
                        stdin=slave, stdout=slave, stderr=subprocess.PIPE, env=env, timeout=5,
                    )
                finally:
                    os.close(slave)
                    os.close(master)
                assert result.returncode == 0, (entry["name"], agent, result.stderr)
                actual = observed.read_text().strip()
                assert actual == str(expected), (entry["name"], agent, actual, expected)

    for entry in json.loads(sys.argv[1]):
        with tempfile.TemporaryDirectory() as tmp:
            check_shell(entry, Path(tmp))
    PY
    touch "$out"
  '';

  workstation-clients-contract = pkgs.runCommand "workstation-clients-contract" { } ''
    ${
      if workstationClientsAgree then
        ""
      else
        throw "Neumann, Torvalds, and Turing must share one T3 desktop, Grok Bot, and Moonlight client with generated mimeapps."
    }
    ${lib.getExe pkgs.python3} - ${
      lib.escapeShellArg (
        builtins.toJSON (
          map (e: {
            inherit (e) name;
            file = toString e.file;
          }) workstationMimeappsFiles
        )
      )
    } <<'PY'
    import configparser
    import json
    import sys

    for entry in json.loads(sys.argv[1]):
        parser = configparser.ConfigParser(interpolation=None)
        parser.optionxform = str
        parser.read(entry["file"], encoding="utf-8")
        assert parser.has_section("Default Applications"), (entry["name"], "missing [Default Applications]")
        defaults = parser["Default Applications"]
        for scheme in ("x-scheme-handler/grokbot", "x-scheme-handler/sand"):
            handlers = [h for h in defaults.get(scheme, "").split(";") if h]
            assert handlers == ["grok-bot.desktop"], (entry["name"], scheme, handlers)
    PY
    touch "$out"
  '';

  ritchie-rdp-contract =
    let
      ritchieKeyringContractOk =
        lib.all
          (
            system:
            let
              pamText = builtins.unsafeDiscardStringContext system.config.security.pam.services.greetd.text;
            in
            system.config.services.gnome.gnome-keyring.enable
            && lib.hasInfix "pam_gnome_keyring.so" pamText
            && system.config.services.pipewire.pulse.enable
            && system.config.xdg.portal.config.niri."org.freedesktop.impl.portal.Secret" == "gnome-keyring"
          )
          [
            neumann
            torvalds
            turing
          ];
      ritchieActivationFile = pkgs.writeText "ritchie-remmina-activation" ritchieRdpActivationData;
    in
    if !ritchieRdpProjectionOk then
      throw "The Neumann, Torvalds, and Turing Ritchie RDP projections disagree."
    else if !ritchieKeyringContractOk then
      throw "The Ritchie RDP client requires the workstation GNOME Keyring and Secret portal contract."
    else
      pkgs.runCommand "ritchie-rdp-contract" { } ''
            mkdir -m 0700 "$TMPDIR/home" "$TMPDIR/runtime"
        full_version="$TMPDIR/remmina-full-version"
        HOME="$TMPDIR/home" XDG_RUNTIME_DIR="$TMPDIR/runtime" \
          ${lib.getExe pkgs.remmina} --full-version >"$full_version" 2>&1
        for expected in "H.264 Yes" "glibsecret"; do
          if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$full_version"; then
            echo "Remmina runtime capability is missing: $expected" >&2
            exit 1
          fi
        done

        for desktop in ${
          lib.escapeShellArgs (lib.unique (map (client: client.desktopFile) ritchieRdpClients))
        }; do
          test -f "$desktop"
          for expected in \
            ${lib.escapeShellArg "Exec=${ritchieRdpLauncher}"} \
            ${lib.escapeShellArg "Name=Ritchie Remote Desktop"} \
            ${lib.escapeShellArg "StartupWMClass=org.remmina.Remmina"} \
            ${lib.escapeShellArg "Terminal=false"}; do
            if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$desktop"; then
              echo "Ritchie desktop entry is missing: $expected" >&2
              exit 1
            fi
          done
        done

        # Exercise the shipped scripts with private files and a Remmina recorder.
        profile_dir="$TMPDIR/profiles"
        export RITCHIE_TEST_CONNECTION="$TMPDIR/connection"
        export RITCHIE_TEST_PATH="$TMPDIR/remmina-path"
        cat > "$TMPDIR/remmina" <<'EOF'
        #!${pkgs.runtimeShell}
        printf '%s\n' "$@" > "$RITCHIE_TEST_CONNECTION"
        printf '%s\n' "$PATH" > "$RITCHIE_TEST_PATH"
        EOF
        chmod +x "$TMPDIR/remmina"
        substitute ${lib.escapeShellArg ritchieRdpLauncher} "$TMPDIR/ritchie-rdp" \
          --replace-fail ${lib.escapeShellArg ritchieRdpProfileDir} "$profile_dir" \
          --replace-fail ${lib.escapeShellArg (lib.getExe pkgs.remmina)} "$TMPDIR/remmina"

        cat > "$TMPDIR/activation-prologue" <<'EOF'
        run() {
          if [ -n "''${DRY_RUN:-}" ]; then return 0; fi
          "$@"
          # Let another writer win as soon as its destination directory exists.
          if [[ -n "''${RITCHIE_TEST_COLLISION:-}" && -d "''${RITCHIE_TEST_COLLISION%/*}" ]]; then
            ln "$TMPDIR/unmanaged" "$RITCHIE_TEST_COLLISION"
            unset RITCHIE_TEST_COLLISION
          fi
        }
        errorEcho() { printf '%s\n' "$*" >&2; }
        verboseEcho() { :; }
        EOF

        substitute ${lib.escapeShellArg (toString ritchieActivationFile)} "$TMPDIR/activation" \
          --replace-fail ${lib.escapeShellArg ritchieRdpProfileDir} "$profile_dir"
        cat "$TMPDIR/activation-prologue" "$TMPDIR/activation" > "$TMPDIR/activate-ritchie"

        rm -rf "$profile_dir"
        mkdir "$profile_dir"
        rm -f "$RITCHIE_TEST_CONNECTION"
          if "$BASH" "$TMPDIR/ritchie-rdp"; then
            echo "Ritchie launcher accepted a missing profile" >&2
            exit 1
          fi
          test ! -e "$RITCHIE_TEST_CONNECTION"
          rmdir "$profile_dir"

          DRY_RUN=1 "$BASH" -e "$TMPDIR/activate-ritchie"
          test ! -e "$profile_dir"
          "$BASH" -e "$TMPDIR/activate-ritchie"
          seed="$profile_dir/nixconf-ritchie-seed.remmina"
          test "$(stat -c %a "$profile_dir")" = 700
          test "$(stat -c %a "$seed")" = 600
          for expected in \
            '[remmina]' \
            nixconf_id=ritchie-rdp-v1 \
            protocol=RDP \
            server=ritchie \
            password= \
            security=nla \
            audio-output=sys:pulse \
            cert_ignore=0 \
            gateway_usage=0 \
            ssh_tunnel_enabled=0; do
            if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$seed"; then
              echo "Seeded Ritchie Remmina profile is missing: $expected" >&2
              exit 1
            fi
          done
          if ${pkgs.gnugrep}/bin/grep -Eq \
            '^(password=.+|cert_ignore=1|drive=.+|microphone=.+|usb=.+|share(printer|serial|parallel|smartcard)=1|server=100\.)' \
            "$seed"; then
            echo "Seeded Ritchie Remmina profile contains a secret, certificate bypass, fixed IP, or device redirection." >&2
            exit 1
          fi

          edited="$profile_dir/edited Ritchie.remmina"
          mv "$seed" "$edited"
          printf '\n# a user edit\n' >> "$edited"
          cp "$edited" "$TMPDIR/edited-profile"
          # An unrelated unmarked .remmina profile must be ignored by both activation and launcher.
          printf '[remmina]\nname=Unrelated\nprotocol=RDP\n' > "$profile_dir/other.remmina"
          "$BASH" -e "$TMPDIR/activate-ritchie"
          test ! -e "$seed"
          cmp "$TMPDIR/edited-profile" "$edited"

          PATH="/sentinel/session/bin:$PATH" "$BASH" "$TMPDIR/ritchie-rdp"
          printf -- '--connect\n%s\n' "$edited" > "$TMPDIR/expected-connection"
          cmp "$TMPDIR/expected-connection" "$RITCHIE_TEST_CONNECTION"
          ${pkgs.gnugrep}/bin/grep -Fq -- "/sentinel/session/bin" "$RITCHIE_TEST_PATH"
          rm "$RITCHIE_TEST_CONNECTION" "$RITCHIE_TEST_PATH"

          # An unreadable .remmina profile must fail closed in both launcher and activation.
          printf '[remmina]\nnixconf_id=ritchie-rdp-v1\n' > "$profile_dir/unreadable.remmina"
          chmod 000 "$profile_dir/unreadable.remmina"
          if "$BASH" "$TMPDIR/ritchie-rdp" >/dev/null 2>&1; then
            chmod 600 "$profile_dir/unreadable.remmina"
            echo "Ritchie launcher ignored an unreadable profile" >&2
            exit 1
          fi
          test ! -e "$RITCHIE_TEST_CONNECTION"
          if "$BASH" -e "$TMPDIR/activate-ritchie" >/dev/null 2>&1; then
            chmod 600 "$profile_dir/unreadable.remmina"
            echo "Ritchie activation ignored an unreadable profile" >&2
            exit 1
          fi
          chmod 600 "$profile_dir/unreadable.remmina"
          rm -f "$profile_dir/unreadable.remmina" "$profile_dir/other.remmina"

          # Unreadable (search-only 100) and unsearchable (read-only 400) profile directories
          # must fail closed with launcher exit 2 (not exit 1 missing-profile) and never seed.
          for bad_mode in 100 400; do
            chmod "$bad_mode" "$profile_dir"
            rc=0
            "$BASH" "$TMPDIR/ritchie-rdp" >/dev/null 2>&1 || rc=$?
            if [ "$rc" -ne 2 ]; then
              chmod 700 "$profile_dir"
              echo "Ritchie launcher exited $rc (expected 2) on mode-$bad_mode profile directory" >&2
              exit 1
            fi
            test ! -e "$RITCHIE_TEST_CONNECTION"
            if "$BASH" -e "$TMPDIR/activate-ritchie" >/dev/null 2>&1; then
              chmod 700 "$profile_dir"
              echo "Ritchie activation ignored a mode-$bad_mode profile directory" >&2
              exit 1
            fi
            chmod 700 "$profile_dir"
            test ! -e "$seed"
          done

          if "$BASH" "$TMPDIR/ritchie-rdp" unrelated.remmina; then
            echo "Ritchie launcher accepted an argument" >&2
            exit 1
          fi
          test ! -e "$RITCHIE_TEST_CONNECTION"

          cp "$edited" "$profile_dir/duplicate.remmina"
          if "$BASH" "$TMPDIR/ritchie-rdp"; then
            echo "Ritchie launcher accepted an ambiguous profile" >&2
            exit 1
          fi
          test ! -e "$RITCHIE_TEST_CONNECTION"
          rm "$edited" "$profile_dir/duplicate.remmina"

          # Check identity as well as content, mode and the full directory inventory.
          assert_unmanaged_seed() {
            test "$seed" -ef "$TMPDIR/unmanaged"
            printf '%s\n' unmanaged | cmp - "$seed"
            test "$(stat -c %a "$seed")" = 640
            test -z "$(find "$profile_dir" -mindepth 1 ! -path "$seed" -print -quit)"
          }
          printf '%s\n' unmanaged > "$TMPDIR/unmanaged"
          chmod 0640 "$TMPDIR/unmanaged"
          rmdir "$profile_dir"
          if RITCHIE_TEST_COLLISION="$seed" "$BASH" -e "$TMPDIR/activate-ritchie"; then
            echo "Ritchie activation replaced a concurrently created seed" >&2
            exit 1
          fi
          assert_unmanaged_seed
          if "$BASH" -e "$TMPDIR/activate-ritchie"; then
            echo "Ritchie activation accepted an unmarked seed collision" >&2
            exit 1
          fi
          assert_unmanaged_seed
          rm "$seed"
          ln -s "$profile_dir/untouched" "$seed"
          if "$BASH" -e "$TMPDIR/activate-ritchie"; then
            echo "Ritchie activation accepted a seed symlink" >&2
            exit 1
          fi
          test -L "$seed"
          test ! -e "$profile_dir/untouched"

        touch "$out"
      '';

}
