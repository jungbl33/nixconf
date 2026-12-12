{
  config,
  lib,
  pkgs,
  ...
}:
let
  ritchieRemminaProfileMarker = "nixconf_id=ritchie-rdp-v1";
  ritchieRemminaProfile = pkgs.writeText "ritchie.remmina" ''
    [remmina]
    ${ritchieRemminaProfileMarker}
    name=Ritchie
    group=Tailscale
    protocol=RDP
    server=ritchie
    username=User
    domain=RITCHIE
    password=
    resolution_mode=2
    scale=2
    viewmode=1
    colordepth=99
    network=autodetect
    quality=9
    security=nla
    sound=local
    audio-output=sys:pulse
    disableclipboard=0
    disablepasswordstoring=0
    cert_ignore=0
    disableautoreconnect=0
    rdp_reconnect_attempts=10
    multitransport=1
    multimon=0
    force_multimon=0
    span=0
    drive=
    microphone=
    usb=
    shareprinter=0
    shareserial=0
    shareparallel=0
    sharesmartcard=0
    gateway_usage=0
    ssh_tunnel_enabled=0
  '';
  ritchieRemminaProfileDir = "${config.xdg.dataHome}/remmina";
  ritchieRemminaSeedPath = "${ritchieRemminaProfileDir}/nixconf-ritchie-seed.remmina";
  seedRitchieProfile = pkgs.writeShellScript "seed-ritchie-remmina-profile" ''
    set -eu
    staged=$(${lib.getExe' pkgs.coreutils "mktemp"} "$1/.ritchie.XXXXXXXX")
    trap '${lib.getExe' pkgs.coreutils "rm"} -f -- "$staged"' EXIT
    ${lib.getExe' pkgs.coreutils "cat"} ${ritchieRemminaProfile} > "$staged"
    ${lib.getExe' pkgs.coreutils "ln"} -T -- "$staged" "$2"
  '';
  ritchieRdp = pkgs.writeShellApplication {
    name = "ritchie-rdp";
    inheritPath = false;
    runtimeInputs = [ pkgs.gnugrep ];
    runtimeEnv = {
      RITCHIE_REMMINA_DIR = ritchieRemminaProfileDir;
      RITCHIE_REMMINA_MARKER = ritchieRemminaProfileMarker;
    };
    text = ''
      if [ "$#" -ne 0 ]; then
        printf '%s\n' 'ritchie-rdp does not accept command-line arguments.' >&2
        exit 2
      fi

      profiles=()
      shopt -s nullglob
      for candidate in "$RITCHIE_REMMINA_DIR"/*.remmina; do
        if [ -f "$candidate" ] && grep -Fqx -- "$RITCHIE_REMMINA_MARKER" "$candidate"; then
          profiles+=("$candidate")
        fi
      done
      shopt -u nullglob

      if [ "''${#profiles[@]}" -eq 0 ]; then
        printf '%s\n' 'The managed Ritchie Remmina profile is missing; activate the Home Manager configuration first.' >&2
        exit 1
      fi
      if [ "''${#profiles[@]}" -ne 1 ]; then
        printf '%s\n' 'Multiple managed Ritchie Remmina profiles exist; keep exactly one profile with the nixconf marker.' >&2
        exit 1
      fi

      exec ${lib.getExe pkgs.remmina} --connect "''${profiles[0]}"
    '';
  };
in
{
  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    settings.orion = {
      HostName = "91.200.242.43";
      User = "jungblee";
      ForwardAgent = true;
    };
  };

  home.packages = [
    pkgs.remmina
    ritchieRdp
  ];

  # Remmina saves profile preferences and the keyring marker beside its
  # separate mutable FreeRDP certificate state. Seed a private mutable copy
  # once and leave all subsequent edits under the user's control.
  home.activation.seedRitchieRemminaProfile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    profile_dir=${lib.escapeShellArg ritchieRemminaProfileDir}
    profile_marker=${lib.escapeShellArg ritchieRemminaProfileMarker}
    seed_path=${lib.escapeShellArg ritchieRemminaSeedPath}
    managed_profile_found=0

    shopt -s nullglob
    for candidate in "$profile_dir"/*.remmina; do
      if [ -f "$candidate" ] && ${lib.getExe pkgs.gnugrep} -Fqx -- "$profile_marker" "$candidate"; then
        managed_profile_found=1
        break
      fi
    done
    shopt -u nullglob

    if [ "$managed_profile_found" -eq 0 ]; then
      if [ -e "$seed_path" ] || [ -L "$seed_path" ]; then
        errorEcho "Refusing to overwrite the unmarked Ritchie Remmina seed path: $seed_path"
        exit 1
      fi
      verboseEcho "Seeding the Ritchie Remmina profile"
      run ${lib.getExe' pkgs.coreutils "install"} -d -m 0700 "$profile_dir"
      run ${seedRitchieProfile} "$profile_dir" "$seed_path"
    else
      verboseEcho "Preserving the existing Ritchie Remmina profile"
    fi
  '';

  xdg.desktopEntries.ritchie-rdp = {
    name = "Ritchie Remote Desktop";
    genericName = "Remote Desktop";
    comment = "Control Ritchie privately over Tailscale";
    exec = lib.getExe ritchieRdp;
    icon = "org.remmina.Remmina";
    terminal = false;
    startupNotify = true;
    categories = [
      "Network"
      "RemoteAccess"
    ];
    settings = {
      Keywords = "RDP;Remote Desktop;Windows;Tailscale;Ritchie;";
      StartupWMClass = "org.remmina.Remmina";
    };
  };
}
