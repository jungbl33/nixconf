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
  # Shared marker discovery distinguishes non-matches (exit 1) from read errors
  # (exit >= 2 or unreadable regular files) so neither launcher nor activation
  # silently seeds a duplicate or overlooks ambiguity when a profile is unreadable.
  discoverRitchieProfiles = ''
    discover_ritchie_profiles() {
      local dir="$1" marker="$2" candidate="" rc=0 had_nullglob=0
      discovered_profiles=()
      if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
        return 0
      fi
      if [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
        printf 'Unable to inspect Remmina profile directory: %s\n' "$dir" >&2
        return 2
      fi
      shopt -q nullglob && had_nullglob=1
      shopt -s nullglob
      for candidate in "$dir"/*.remmina; do
        if [ -f "$candidate" ]; then
          rc=0
          ${lib.getExe pkgs.gnugrep} -Fqx -- "$marker" "$candidate" || rc=$?
          if [ "$rc" -eq 0 ]; then
            discovered_profiles+=("$candidate")
          elif [ "$rc" -ne 1 ]; then
            [ "$had_nullglob" -eq 1 ] || shopt -u nullglob
            printf 'Unable to inspect Remmina profile: %s\n' "$candidate" >&2
            return 2
          fi
        fi
      done
      [ "$had_nullglob" -eq 1 ] || shopt -u nullglob
    }
  '';
  seedRitchieProfile = pkgs.writeShellScript "seed-ritchie-remmina-profile" ''
    set -eu
    staged=$(${lib.getExe' pkgs.coreutils "mktemp"} "$1/.ritchie.XXXXXXXX")
    trap '${lib.getExe' pkgs.coreutils "rm"} -f -- "$staged"' EXIT
    ${lib.getExe' pkgs.coreutils "cat"} ${ritchieRemminaProfile} > "$staged"
    ${lib.getExe' pkgs.coreutils "ln"} -T -- "$staged" "$2"
  '';
  ritchieRdp = pkgs.writeShellApplication {
    name = "ritchie-rdp";
    runtimeEnv = {
      RITCHIE_REMMINA_DIR = ritchieRemminaProfileDir;
      RITCHIE_REMMINA_MARKER = ritchieRemminaProfileMarker;
    };
    text = ''
      if [ "$#" -ne 0 ]; then
        printf '%s\n' 'ritchie-rdp does not accept command-line arguments.' >&2
        exit 2
      fi

      ${discoverRitchieProfiles}
      discover_ritchie_profiles "$RITCHIE_REMMINA_DIR" "$RITCHIE_REMMINA_MARKER"

      if [ "''${#discovered_profiles[@]}" -eq 0 ]; then
        printf '%s\n' 'The managed Ritchie Remmina profile is missing; activate the Home Manager configuration first.' >&2
        exit 1
      fi
      if [ "''${#discovered_profiles[@]}" -ne 1 ]; then
        printf '%s\n' 'Multiple managed Ritchie Remmina profiles exist; keep exactly one profile with the nixconf marker.' >&2
        exit 1
      fi

      exec ${lib.getExe pkgs.remmina} --connect "''${discovered_profiles[0]}"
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

    settings.vega = {
      HostName = "vega";
      User = "jungblee";
    };
  };

  home.packages = [
    pkgs.remmina
    ritchieRdp
  ];

  # Remmina saves profile preferences and the keyring marker beside its
  # separate mutable FreeRDP certificate state. Seed a private mutable copy
  # once and leave all subsequent edits under the user's control. Warn and skip
  # seeding on unreadable or colliding paths rather than aborting Home Manager
  # activation for an optional RDP profile.
  home.activation.seedRitchieRemminaProfile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    profile_dir=${lib.escapeShellArg ritchieRemminaProfileDir}
    profile_marker=${lib.escapeShellArg ritchieRemminaProfileMarker}
    seed_path=${lib.escapeShellArg ritchieRemminaSeedPath}
    ${discoverRitchieProfiles}

    if ! discover_ritchie_profiles "$profile_dir" "$profile_marker"; then
      warnEcho "Skipping Ritchie Remmina profile seed while an existing .remmina profile is unreadable"
    elif [ "''${#discovered_profiles[@]}" -eq 0 ]; then
      if [ -e "$seed_path" ] || [ -L "$seed_path" ]; then
        warnEcho "Skipping Ritchie Remmina profile seed; refusing to overwrite unmarked path: $seed_path"
      else
        verboseEcho "Seeding the Ritchie Remmina profile"
        run ${lib.getExe' pkgs.coreutils "install"} -d -m 0700 "$profile_dir"
        run ${seedRitchieProfile} "$profile_dir" "$seed_path"
      fi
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
