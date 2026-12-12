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
  fleetBashrcFiles = map (entry: {
    inherit (entry) name;
    file = entry.system.config.home-manager.users.jungblee.home.file.".bashrc".source;
  }) fleetSystems;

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
    ${lib.concatMapStringsSep "\n" (entry: ''
      ${lib.getExe pkgs.python3} - ${lib.escapeShellArg entry.name} ${lib.escapeShellArg "${entry.file}"} <<'PY'
      import re
      import sys
      from pathlib import Path

      host, path = sys.argv[1], sys.argv[2]
      text = Path(path).read_text(encoding="utf-8")
      agent = re.search(r'export SSH_AUTH_SOCK="/home/jungblee/\.ssh/auth_sock"', text)
      trampoline = re.search(r"exec /nix/store/[^\s]+/bin/nu\b", text)
      assert agent is not None, f"{host} .bashrc missing forwarded SSH_AUTH_SOCK export"
      assert trampoline is not None, f"{host} .bashrc missing Nushell exec trampoline"
      assert agent.start() < trampoline.start(), (
          f"{host} .bashrc must export SSH_AUTH_SOCK before exec nu"
      )
      PY
    '') fleetBashrcFiles}
    touch "$out"
  '';

  workstation-clients-contract = pkgs.runCommand "workstation-clients-contract" { } ''
    ${
      if workstationClientsAgree then
        ""
      else
        throw "Neumann, Torvalds, and Turing must share one T3 desktop, Grok Bot, and Moonlight client with generated mimeapps."
    }
    ${lib.concatMapStringsSep "\n" (entry: ''
      for expected in \
        'x-scheme-handler/grokbot=grok-bot.desktop' \
        'x-scheme-handler/sand=grok-bot.desktop'; do
        if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" ${lib.escapeShellArg (toString entry.file)}; then
          echo "generated mimeapps.list on ${entry.name} is missing: $expected" >&2
          exit 1
        fi
      done
    '') workstationMimeappsFiles}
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
              rules = system.config.security.pam.services.greetd.rules;
            in
            system.config.services.gnome.gnome-keyring.enable
            && lib.hasInfix "pam_gnome_keyring.so" pamText
            && (rules.auth.gnome_keyring.order > rules.auth.login.order)
            && (rules.session.gnome_keyring.order > rules.session.login.order)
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
          if [ -n "''${RITCHIE_TEST_COLLISION:-}" ] && [ "$2" = -d ]; then
            printf '%s\n' unmanaged > "$seed_path"
            chmod 0640 "$seed_path"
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
          "$BASH" -e "$TMPDIR/activate-ritchie"
          test ! -e "$seed"
          cmp "$TMPDIR/edited-profile" "$edited"

          PATH="/sentinel/session/bin:$PATH" "$BASH" "$TMPDIR/ritchie-rdp"
          printf -- '--connect\n%s\n' "$edited" > "$TMPDIR/expected-connection"
          cmp "$TMPDIR/expected-connection" "$RITCHIE_TEST_CONNECTION"
          ${pkgs.gnugrep}/bin/grep -Fq -- "/sentinel/session/bin" "$RITCHIE_TEST_PATH"
          rm "$RITCHIE_TEST_CONNECTION" "$RITCHIE_TEST_PATH"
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

          # Another writer creates the seed after the initial existence check.
          if RITCHIE_TEST_COLLISION=1 "$BASH" -e "$TMPDIR/activate-ritchie"; then
            echo "Ritchie activation replaced a concurrently created seed" >&2
            exit 1
          fi
          test "$(cat "$seed")" = unmanaged
          test "$(stat -c %a "$seed")" = 640
          test -z "$(find "$profile_dir" -name '.ritchie.*' -print -quit)"
          if "$BASH" -e "$TMPDIR/activate-ritchie"; then
            echo "Ritchie activation accepted an unmarked seed collision" >&2
            exit 1
          fi
          test "$(cat "$seed")" = unmanaged
          test "$(stat -c %a "$seed")" = 640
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
