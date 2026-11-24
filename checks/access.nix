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
          &&
            (home.xdg.mimeApps.defaultApplications."x-scheme-handler/grokbot" or [ ]) == [ "grok-bot.desktop" ]
          && (home.xdg.mimeApps.defaultApplications."x-scheme-handler/sand" or [ ]) == [ "grok-bot.desktop" ]
        )
        [
          neumannHome
          torvaldsHome
          turingHome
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
      desktop = home.xdg.desktopEntries.ritchie-rdp or null;
      activation = home.home.activation.seedRitchieRemminaProfile or null;
    in
    {
      inherit
        name
        package
        remmina
        desktop
        desktopPackage
        activation
        ;
      expectedProfileDir = "${home.xdg.dataHome}/remmina";
      launcher =
        if package == null then
          throw "${name} is missing the declarative Ritchie RDP client."
        else
          lib.getExe package;
      profile =
        if package == null || !(package ? profile) then
          throw "${name} is missing the declarative Ritchie Remmina profile."
        else
          package.profile;
      profileDir =
        if package == null || !(package ? profileDir) then
          throw "${name} is missing the mutable Ritchie Remmina profile directory."
        else
          package.profileDir;
      profileMarker =
        if package == null || !(package ? profileMarker) then
          throw "${name} is missing the Ritchie Remmina profile marker."
        else
          package.profileMarker;
      seedPath =
        if package == null || !(package ? seedPath) then
          throw "${name} is missing the Ritchie Remmina seed path."
        else
          package.seedPath;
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
  ritchieRdpLauncher = (builtins.head ritchieRdpClients).launcher;
  ritchieRdpProfile = (builtins.head ritchieRdpClients).profile;
  ritchieRdpProfileDir = (builtins.head ritchieRdpClients).profileDir;
  ritchieRdpProfileMarker = (builtins.head ritchieRdpClients).profileMarker;
  ritchieRdpSeedPath = (builtins.head ritchieRdpClients).seedPath;
  ritchieRdpProjectionOk = lib.all (
    client:
    client.desktop != null
    && client.remmina != null
    && client.remmina.outPath == pkgs.remmina.outPath
    && client.activation != null
    && client.desktop.exec == client.launcher
    && client.desktop.icon == "org.remmina.Remmina"
    && !client.desktop.terminal
    && client.desktop.startupNotify
    &&
      client.desktop.categories == [
        "Network"
        "RemoteAccess"
      ]
    &&
      client.desktop.settings == {
        Keywords = "RDP;Remote Desktop;Windows;Tailscale;Ritchie;";
        StartupWMClass = "org.remmina.Remmina";
      }
    && client.launcher == ritchieRdpLauncher
    && client.profile.outPath == ritchieRdpProfile.outPath
    && client.profileDir == ritchieRdpProfileDir
    && client.profileDir == client.expectedProfileDir
    && client.profileMarker == ritchieRdpProfileMarker
    && client.seedPath == ritchieRdpSeedPath
    && client.seedPath == "${client.profileDir}/nixconf-ritchie-seed.remmina"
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
        lib.optional (!tailscale.enable) "disabled"
        ++ lib.optional (!tailscale.openFirewall) "direct-udp-closed"
        ++ lib.optional (tailscale.authKeyFile != null) "declarative-auth-key"
        ++ lib.optional (tailscale.extraUpFlags != [ ]) "implicit-up-flags"
        ++ lib.optional (
          !(lib.elem tailscale.port cfg.networking.firewall.allowedUDPPorts)
        ) "transport-port-closed"
        ++ lib.optional (lib.elem tailscale.interfaceName cfg.networking.firewall.trustedInterfaces) "trusted-interface";
    in
    map (failure: "${entry.name}:${failure}") failures
  ) fleetSystems;

  firewallOpensTcpPort =
    firewall: port:
    lib.elem port firewall.allowedTCPPorts
    || lib.any (range: port >= range.from && port <= range.to) firewall.allowedTCPPortRanges;
  orionPublicT3Ports =
    builtins.filter
      (
        port:
        firewallOpensTcpPort orion.config.networking.firewall port
        || lib.any (interface: firewallOpensTcpPort interface port) (
          lib.attrValues orion.config.networking.firewall.interfaces
        )
      )
      [
        443
        39773
      ];

  orionAddresses = orion.config.networking.interfaces.ens3.ipv4.addresses;
  orionAddress =
    if builtins.length orionAddresses == 1 then
      (builtins.head orionAddresses).address
    else
      throw "The Orion access contract requires exactly one ens3 IPv4 address.";
  torvaldsSshConfig = torvalds.config.home-manager.users.jungblee.home.file.".ssh/config".text;
  torvaldsSshConfigFile = pkgs.writeText "torvalds-ssh-config" torvaldsSshConfig;

in
{
  tailscale-fleet-contract = pkgs.runCommand "tailscale-fleet-contract" { } ''
    ${
      if tailscaleFleetFailures == [ ] then
        ""
      else
        throw "Tailscale fleet contracts failed: ${lib.concatStringsSep ", " tailscaleFleetFailures}"
    }
    ${
      if orionPublicT3Ports == [ ] then
        ""
      else
        throw "Orion exposes T3 ingress ports through the host firewall: ${
          lib.concatMapStringsSep ", " toString orionPublicT3Ports
        }"
    }
    touch "$out"
  '';

  orion-access-contract = pkgs.runCommand "orion-access-contract" { } ''
    resolved="$(${pkgs.openssh}/bin/ssh -G -F ${torvaldsSshConfigFile} orion)"
    for expected in \
      ${lib.escapeShellArg "hostname ${orionAddress}"} \
      ${lib.escapeShellArg "user jungblee"} \
      ${lib.escapeShellArg "forwardagent yes"}; do
      if ! printf '%s\n' "$resolved" | ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected"; then
        echo "effective Orion SSH contract is missing: $expected" >&2
        exit 1
      fi
    done
    touch "$out"
  '';

  workstation-clients-contract = pkgs.runCommand "workstation-clients-contract" { } ''
    ${
      if workstationClientsAgree then
        ""
      else
        throw "Neumann, Torvalds, and Turing must share one T3 desktop, Grok Bot, and Moonlight client with Grok callbacks."
    }
    touch "$out"
  '';

  ritchie-rdp-contract = pkgs.runCommand "ritchie-rdp-contract" { } ''
    ${
      if ritchieRdpProjectionOk then
        ""
      else
        throw "The Neumann, Torvalds, and Turing Ritchie RDP projections disagree."
    }

    ${
      if
        lib.all
          (
            system:
            system.config.services.gnome.gnome-keyring.enable
            && system.config.security.pam.services.greetd.enableGnomeKeyring
            && system.config.services.pipewire.pulse.enable
            && system.config.xdg.portal.config.niri."org.freedesktop.impl.portal.Secret" == "gnome-keyring"
          )
          [
            neumann
            torvalds
            turing
          ]
      then
        ""
      else
        throw "The Ritchie RDP client requires the workstation GNOME Keyring and Secret portal contract."
    }

    profile=${lib.escapeShellArg ritchieRdpProfile}
    test -f "$profile"
    for expected in \
      '[remmina]' \
      nixconf_id=ritchie-rdp-v1 \
      name=Ritchie \
      group=Tailscale \
      protocol=RDP \
      server=ritchie \
      username=User \
      domain=RITCHIE \
      password= \
      resolution_mode=2 \
      scale=2 \
      viewmode=1 \
      colordepth=99 \
      network=autodetect \
      quality=9 \
      security=nla \
      sound=local \
      audio-output=sys:pulse \
      disableclipboard=0 \
      disablepasswordstoring=0 \
      cert_ignore=0 \
      disableautoreconnect=0 \
      rdp_reconnect_attempts=10 \
      multitransport=1 \
      multimon=0 \
      force_multimon=0 \
      span=0 \
      drive= \
      microphone= \
      usb= \
      shareprinter=0 \
      shareserial=0 \
      shareparallel=0 \
      sharesmartcard=0 \
      gateway_usage=0 \
      ssh_tunnel_enabled=0; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$profile"; then
        echo "Ritchie Remmina template is missing: $expected" >&2
        exit 1
      fi
    done

    if ${pkgs.gnugrep}/bin/grep -Eq \
      '^(password=.+|cert_ignore=1|drive=.+|microphone=.+|usb=.+|share(printer|serial|parallel|smartcard)=1|server=100\.)' \
      "$profile"; then
      echo "Ritchie Remmina template contains a secret, certificate bypass, fixed IP, or device redirection." >&2
      exit 1
    fi

    rdp_plugin=${pkgs.remmina}/lib/remmina/plugins/remmina-plugin-rdp.so
    secret_plugin=${pkgs.remmina}/lib/remmina/plugins/remmina-plugin-secret.so
    test -f "$rdp_plugin"
    test -f "$secret_plugin"

    rdp_needed="$TMPDIR/rdp-needed"
    secret_needed="$TMPDIR/secret-needed"
    ${lib.getExe pkgs.patchelf} --print-needed "$rdp_plugin" >"$rdp_needed"
    ${lib.getExe pkgs.patchelf} --print-needed "$secret_plugin" >"$secret_needed"
    for expected in libfreerdp-client3.so.3 libfreerdp3.so.3 libwinpr3.so.3; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$rdp_needed"; then
        echo "Remmina RDP plugin is not linked to the reviewed FreeRDP 3 backend: $expected" >&2
        exit 1
      fi
    done
    if ! ${pkgs.gnugrep}/bin/grep -Fqx -- libsecret-1.so.0 "$secret_needed"; then
      echo "Remmina is missing the GNOME Keyring/libsecret credential backend." >&2
      exit 1
    fi

    mkdir -m 0700 "$TMPDIR/home" "$TMPDIR/runtime"
    full_version="$TMPDIR/remmina-full-version"
    HOME="$TMPDIR/home" XDG_RUNTIME_DIR="$TMPDIR/runtime" \
      ${lib.getExe pkgs.remmina} --full-version >"$full_version" 2>&1
    for expected in \
      ${lib.escapeShellArg "RDP plugin: ${pkgs.remmina.version}"} \
      ${lib.escapeShellArg "Compiled with libfreerdp ${pkgs.freerdp.version}"} \
      ${lib.escapeShellArg "Running with libfreerdp ${pkgs.freerdp.version}"} \
      ${lib.escapeShellArg "H.264 Yes"} \
      ${lib.escapeShellArg "glibsecret"} \
      ${lib.escapeShellArg "WITH_FREERDP3=ON"} \
      ${lib.escapeShellArg "WITH_LIBSECRET=ON"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$full_version"; then
        echo "Remmina runtime capability is missing: $expected" >&2
        exit 1
      fi
    done

    for launcher in ${lib.escapeShellArgs (map (client: client.launcher) ritchieRdpClients)}; do
      test -x "$launcher"
      for expected in \
        ${lib.escapeShellArg (lib.getExe pkgs.remmina)} \
        ${lib.escapeShellArg "RITCHIE_REMMINA_DIR=${ritchieRdpProfileDir}"} \
        ${lib.escapeShellArg "RITCHIE_REMMINA_MARKER='${ritchieRdpProfileMarker}'"} \
        ${lib.escapeShellArg "profiles=()"} \
        ${lib.escapeShellArg ''grep -Fqx -- "$RITCHIE_REMMINA_MARKER" "$candidate"''} \
        ${lib.escapeShellArg ''[ "''${#profiles[@]}" -eq 0 ]''} \
        ${lib.escapeShellArg ''[ "''${#profiles[@]}" -ne 1 ]''} \
        ${lib.escapeShellArg ''--connect "''${profiles[0]}"''}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$launcher"; then
          echo "Ritchie RDP launcher is missing: $expected" >&2
          exit 1
        fi
      done

      for forbidden in \
        sdl-freerdp \
        xfreerdp \
        wlfreerdp \
        ${lib.escapeShellArg "/p:"} \
        ${lib.escapeShellArg "/cert:ignore"} \
        ${lib.escapeShellArg ''"$@"''} \
        ${lib.escapeShellArg "nixconf-ritchie-seed.remmina --connect"} \
        100.97.241.92; do
        if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$launcher"; then
          echo "Ritchie RDP launcher contains forbidden text: $forbidden" >&2
          exit 1
        fi
      done
    done

    for desktop in ${lib.escapeShellArgs (map (client: client.desktopFile) ritchieRdpClients)}; do
      test -f "$desktop"
      for expected in \
        ${lib.escapeShellArg "Exec=${ritchieRdpLauncher}"} \
        ${lib.escapeShellArg "Name=Ritchie Remote Desktop"} \
        ${lib.escapeShellArg "Icon=org.remmina.Remmina"} \
        ${lib.escapeShellArg "StartupNotify=true"} \
        ${lib.escapeShellArg "StartupWMClass=org.remmina.Remmina"} \
        ${lib.escapeShellArg "Terminal=false"}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$desktop"; then
          echo "Ritchie desktop entry is missing: $expected" >&2
          exit 1
        fi
      done
    done

    for activation in ${
      lib.escapeShellArgs (
        map (
          client: pkgs.writeText "${client.name}-ritchie-remmina-activation" client.activation.data
        ) ritchieRdpClients
      )
    }; do
      for expected in \
        ${lib.escapeShellArg "profile_dir=${ritchieRdpProfileDir}"} \
        ${lib.escapeShellArg "profile_marker='${ritchieRdpProfileMarker}'"} \
        ${lib.escapeShellArg "seed_path=${ritchieRdpSeedPath}"} \
        ${lib.escapeShellArg ''[ -f "$candidate" ]''} \
        ${lib.escapeShellArg ''${lib.getExe pkgs.gnugrep} -Fqx -- "$profile_marker" "$candidate"''} \
        ${lib.escapeShellArg ''[ "$managed_profile_found" -eq 0 ]''} \
        ${lib.escapeShellArg ''[ -e "$seed_path" ] || [ -L "$seed_path" ]''} \
        ${lib.escapeShellArg "-d -m 0700"} \
        ${lib.escapeShellArg "-m 0600 ${ritchieRdpProfile}"}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$activation"; then
          echo "Ritchie Remmina seed activation is missing: $expected" >&2
          exit 1
        fi
      done
    done

    touch "$out"
  '';

}
