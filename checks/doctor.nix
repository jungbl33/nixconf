{ pkgs, torvalds }:
let
  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  gtkSettingsFixture = torvaldsHome.xdg.configFile."gtk-3.0/settings.ini".source;
  gtkRootCssFixture = torvaldsHome.xdg.configFile."gtk-3.0/gtk.css".source;
  qt5ctFixture = torvaldsHome.xdg.configFile."qt5ct/qt5ct.conf".source;
  qt6ctFixture = torvaldsHome.xdg.configFile."qt6ct/qt6ct.conf".source;
  expectedJjSignOnPush = torvaldsHome.programs.jujutsu.settings.revsets."git-sign-on-push";
  expectedOrionSshHost = torvaldsHome.programs.ssh.settings.orion.data.HostName;
in
pkgs.runCommand "nixconf-doctor-syntax"
  {
    nativeBuildInputs = [
      pkgs.jujutsu
      pkgs.jq
      pkgs.python3
    ];
    NIXCONF_GTK_SETTINGS_FIXTURE = gtkSettingsFixture;
    NIXCONF_GTK_ROOT_CSS_FIXTURE = gtkRootCssFixture;
    NIXCONF_QT5CT_FIXTURE = qt5ctFixture;
    NIXCONF_QT6CT_FIXTURE = qt6ctFixture;
    NIXCONF_EXPECTED_JJ_SIGN_ON_PUSH = expectedJjSignOnPush;
    NIXCONF_EXPECTED_ORION_SSH_HOST = expectedOrionSshHost;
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
    "$NIXCONF_JQ_EXE" -cn --args '$ARGS.positional' -- "$@" > "$DOCTOR_T3_ARGV_LOG" || exit 1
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
    export NIXCONF_DOCTOR_NO_T3_BIN="$PWD/doctor-no-t3-bin"
    export NIXCONF_DOCTOR_T3_STUB_BIN="$PWD/doctor-t3-stub-bin"
    ${pkgs.nushell}/bin/nu --no-config-file ${../scripts}/doctor.nu --help >/dev/null
    ${pkgs.nushell}/bin/nu --no-config-file -I ${../scripts} ${./doctor-test.nu}
    if ${pkgs.nushell}/bin/nu --no-config-file ${../scripts}/doctor.nu --host invalid > invalid-host.log 2>&1; then
      echo "doctor accepted an invalid host selector" >&2
      exit 1
    fi
    grep -Fq "invalid host " invalid-host.log
    touch "$out"
  ''
