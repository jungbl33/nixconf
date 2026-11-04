{ pkgs }:
let
  gtkSettingsFixture = pkgs.writeText "doctor-gtk-settings.ini" ''
    [Settings]
    gtk-cursor-theme-name=Maple
    gtk-cursor-theme-size=64
    gtk-font-name=Sarasa Gothic J 12
    gtk-icon-theme-name=WhiteSur
  '';
in
pkgs.runCommand "nixconf-doctor-syntax"
  {
    nativeBuildInputs = [
      pkgs.jujutsu
      pkgs.jq
      pkgs.python3
    ];
    NIXCONF_GTK_SETTINGS_FIXTURE = gtkSettingsFixture;
    NIXCONF_JQ_EXE = pkgs.lib.getExe pkgs.jq;
    NIXCONF_COMMUNITY_CACHE_INSPECTOR = ../home/desktop/theme/community-cache-ready.py;
    NIXCONF_COMMUNITY_INVENTORY = builtins.toJSON (
      import ../home/desktop/theme/community-inventory.nix
    );
  }
  ''
    ln -s missing-runtime-target broken-runtime-link
    ln -s ${gtkSettingsFixture} gtk-settings-link
    mkdir -p doctor-no-t3-bin doctor-t3-stub-bin
    cat > doctor-t3-stub-bin/t3 <<'SH'
    #!/bin/sh
    printf '%s\n' "$*" > "$DOCTOR_T3_ARGV_LOG"
    if [ -n "''${DOCTOR_T3_ERR:-}" ]; then
      printf '%s\n' "$DOCTOR_T3_ERR" >&2
    fi
    printf '%s' "''${DOCTOR_T3_OUT:-}"
    exit "''${DOCTOR_T3_RC:-0}"
    SH
    chmod +x doctor-t3-stub-bin/t3
    export NIXCONF_BROKEN_RUNTIME_LINK="$PWD/broken-runtime-link"
    export NIXCONF_GTK_SETTINGS_LINK="$PWD/gtk-settings-link"
    export NIXCONF_MISSING_RUNTIME_PATH="$PWD/missing-runtime-path"
    ${pkgs.nushell}/bin/nu --no-config-file ${../scripts}/doctor.nu --help >/dev/null
    ${pkgs.nushell}/bin/nu --no-config-file -I ${../scripts} ${./doctor-test.nu}
    if ${pkgs.nushell}/bin/nu --no-config-file ${../scripts}/doctor.nu --host invalid > invalid-host.log 2>&1; then
      echo "doctor accepted an invalid host selector" >&2
      exit 1
    fi
    grep -Fq "invalid host " invalid-host.log
    touch "$out"
  ''
