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
      freerdp = lib.findFirst (candidate: lib.getName candidate == "freerdp") null home.home.packages;
      remmina = lib.findFirst (candidate: lib.getName candidate == "remmina") null home.home.packages;
      desktopPackage = lib.findFirst (
        candidate: lib.getName candidate == "ritchie-rdp.desktop"
      ) null home.home.packages;
      legacyActivation = home.home.activation.seedRitchieRemminaProfile or null;
    in
    {
      inherit
        freerdp
        remmina
        legacyActivation
        ;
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
  ritchieFreerdp = ritchieRdpFirst.freerdp;
  ritchieFreerdpFlagsOk =
    ritchieFreerdp != null
    && builtins.elem "-DWITH_OPENH264:BOOL=FALSE" (ritchieFreerdp.cmakeFlags or [ ])
    && builtins.elem "-DWITH_RDPEUDP:BOOL=TRUE" (ritchieFreerdp.cmakeFlags or [ ]);
  ritchieRdpProjectionOk =
    ritchieFreerdpFlagsOk
    && lib.all (
      client:
      client.freerdp != null
      && client.remmina == null
      && client.legacyActivation == null
      && client.freerdp.outPath == ritchieFreerdp.outPath
      && client.launcher == ritchieRdpLauncher
    ) ritchieRdpClients;

  workstationKeyringContractOk =
    lib.all
      (
        system:
        let
          pamText = builtins.unsafeDiscardStringContext system.config.security.pam.services.greetd.text;
        in
        system.config.services.gnome.gnome-keyring.enable
        && lib.hasInfix "pam_gnome_keyring.so" pamText
        && system.config.xdg.portal.config.niri."org.freedesktop.impl.portal.Secret" == "gnome-keyring"
      )
      [
        neumann
        torvalds
        turing
      ];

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
    ${
      if workstationKeyringContractOk then
        ""
      else
        throw "Workstations must keep GNOME Keyring, greetd PAM unlock, and the Secret portal configured."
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
      ritchieAudioContractOk = lib.all (system: system.config.services.pipewire.pulse.enable) [
        neumann
        torvalds
        turing
      ];
      sdlFreerdpBin = lib.getExe' ritchieFreerdp "sdl-freerdp";
    in
    if !ritchieRdpProjectionOk then
      throw "The Neumann, Torvalds, and Turing Ritchie RDP projections disagree or retain legacy Remmina state."
    else if !ritchieAudioContractOk then
      throw "The Ritchie RDP client requires PipeWire PulseAudio compatibility for /sound:sys:pulse."
    else
      pkgs.runCommand "ritchie-rdp-contract" { } ''
        build_config="$TMPDIR/sdl-freerdp-build-config"
        ${sdlFreerdpBin} +buildconfig >"$build_config" 2>&1
        for expected in \
          'WITH_CLIENT_SDL3=(ON|TRUE)' \
          'WITH_CLIENT_SDL2=(OFF|FALSE)' \
          'WITH_OPENH264=(OFF|FALSE)' \
          'WITH_VIDEO_FFMPEG=(ON|TRUE)' \
          'WITH_GFX_H264=(ON|TRUE)' \
          'WITH_RDPEUDP=(ON|TRUE)'; do
          if ! ${pkgs.gnugrep}/bin/grep -Eq -- "$expected" "$build_config"; then
            echo "FreeRDP build capability mismatch: $expected" >&2
            cat "$build_config" >&2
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
            ${lib.escapeShellArg "StartupWMClass=ritchie-rdp"} \
            ${lib.escapeShellArg "Terminal=false"}; do
            if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$desktop"; then
              echo "Ritchie desktop entry is missing: $expected" >&2
              exit 1
            fi
          done
        done

        # Exercise the shipped launcher script with a mock sdl-freerdp recorder.
        export RITCHIE_TEST_ARGS="$TMPDIR/args"
        export RITCHIE_TEST_ENV="$TMPDIR/env"
        cat > "$TMPDIR/sdl-freerdp" <<'EOF'
        #!${pkgs.runtimeShell}
        printf '%s\n' "$@" > "$RITCHIE_TEST_ARGS"
        printf 'SDL_VIDEO_DRIVER=%s\n' "''${SDL_VIDEO_DRIVER:-}" > "$RITCHIE_TEST_ENV"
        EOF
        chmod +x "$TMPDIR/sdl-freerdp"
        substitute ${lib.escapeShellArg ritchieRdpLauncher} "$TMPDIR/ritchie-rdp" \
          --replace-fail ${lib.escapeShellArg sdlFreerdpBin} "$TMPDIR/sdl-freerdp"

        if "$BASH" "$TMPDIR/ritchie-rdp" extra-arg >/dev/null 2>&1; then
          echo "Ritchie launcher accepted an unexpected argument" >&2
          exit 1
        fi
        test ! -e "$RITCHIE_TEST_ARGS"

        "$BASH" "$TMPDIR/ritchie-rdp"
        ${pkgs.gnugrep}/bin/grep -Fqx -- "SDL_VIDEO_DRIVER=wayland" "$RITCHIE_TEST_ENV"
        for expected in \
          /v:ritchie \
          /u:User \
          /d:RITCHIE \
          /sec:nla \
          /cert:tofu \
          /gfx:avc444 \
          /multitransport:udp \
          /network:auto \
          +dynamic-resolution \
          +auto-reconnect \
          /auto-reconnect-max-retries:10 \
          /clipboard:direction-to:all,files-to:off \
          /sound:sys:pulse \
          /t:Ritchie \
          /wm-class:ritchie-rdp; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$RITCHIE_TEST_ARGS"; then
            echo "Ritchie launcher is missing required argument: $expected" >&2
            exit 1
          fi
        done
        if ${pkgs.gnugrep}/bin/grep -Eq \
          '^(/p:|/from-stdin|/cert:ignore|/v:100\.|/drive:|/microphone|/usb|/printer|/smartcard|/serial|/parallel)' \
          "$RITCHIE_TEST_ARGS"; then
          echo "Ritchie launcher passed a secret, certificate bypass, fixed IP, or device redirection." >&2
          exit 1
        fi

        touch "$out"
      '';

}
