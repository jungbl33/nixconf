{ communityThemeIds }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  brightnessctl = lib.getExe pkgs.brightnessctl;
  ghostty = lib.getExe config.programs.ghostty.package;
  noctalia = lib.getExe config.programs.noctalia.package;
  niriusd = "${pkgs.nirius}/bin/niriusd";
  playerctl = lib.getExe pkgs.playerctl;
  wpctl = lib.getExe' pkgs.wireplumber "wpctl";
  yazi = lib.getExe config.programs.yazi.package;
  ghosttyService = "app-com.mitchellh.ghostty.service";

  noctaliaStateDirectory = "${config.xdg.stateHome}/noctalia";
  noctaliaSettingsState = "${noctaliaStateDirectory}/settings.toml";
  communityTemplateDirectory = "${noctaliaStateDirectory}/community-templates";
  runtimeContractMarker = "${noctaliaStateDirectory}/.nixconf-runtime-contracts-v2";
  migrateRuntimeContracts = pkgs.writeText "migrate-noctalia-runtime-contracts-v2.nu" ''
    def main [path next] {
      let data = (open $path)
      let theme = ($data.theme? | default {})
      let without_templates = if (($theme | columns) | any { |name| $name == "templates" }) {
        $data | upsert theme ($theme | reject templates)
      } else {
        $data
      }

      let lockscreen = ($data.lockscreen? | default {})
      let without_enabled = if (($lockscreen | columns) | any { |name| $name == "enabled" }) {
        $lockscreen | reject enabled
      } else {
        $lockscreen
      }
      let without_suspend = if (($without_enabled | columns) | any { |name| $name == "lock_before_suspend" }) {
        $without_enabled | reject lock_before_suspend
      } else {
        $without_enabled
      }
      let without_fingerprint = if (($without_suspend | columns) | any { |name| $name == "fingerprint" }) {
        $without_suspend | reject fingerprint
      } else {
        $without_suspend
      }
      let cleaned = if (($data | columns) | any { |name| $name == "lockscreen" }) {
        $without_templates | upsert lockscreen $without_fingerprint
      } else {
        $without_templates
      }

      $cleaned | to toml | save --force $next
    }
  '';

  # This versioned pre-start migration removes only values now owned by Nix:
  # template topology and the lockscreen security boundary. Noctalia retains
  # sole steady-state ownership of every other mutable setting.
  noctaliaLauncher = pkgs.writeShellScript "start-noctalia-with-runtime-contracts-v2" ''
    set -eu

    state_directory=${lib.escapeShellArg noctaliaStateDirectory}
    settings=${lib.escapeShellArg noctaliaSettingsState}
    marker=${lib.escapeShellArg runtimeContractMarker}

    if [ ! -e "$marker" ]; then
      ${lib.getExe' pkgs.coreutils "mkdir"} -p -- "$state_directory"

      if [ -e "$settings" ]; then
        if [ ! -f "$settings" ]; then
          echo "Noctalia settings path is not a regular file: $settings" >&2
          exit 1
        fi

        staged="$settings.nixconf-runtime-contracts-v2.$$"
        cleanup() {
          ${lib.getExe' pkgs.coreutils "rm"} -f -- "$staged"
        }
        trap cleanup EXIT

        ${lib.getExe pkgs.nushell} ${lib.escapeShellArg (toString migrateRuntimeContracts)} \
          "$settings" "$staged"
        ${noctalia} config validate "$staged"
        ${lib.getExe' pkgs.coreutils "chmod"} --reference="$settings" "$staged"

        if ${lib.getExe' pkgs.diffutils "cmp"} -s -- "$settings" "$staged"; then
          ${lib.getExe' pkgs.coreutils "rm"} -f -- "$staged"
        else
          ${lib.getExe' pkgs.coreutils "mv"} -f -- "$staged" "$settings"
        fi
        trap - EXIT
      fi

      ${lib.getExe' pkgs.coreutils "touch"} "$marker"
    fi

    exec ${lib.escapeShellArg noctalia} "$@"
  '';

  communityCacheReady = ./theme/community-cache-ready.py;

  # Community downloads are asynchronous in Noctalia 5.0. Its ready callback
  # can be deduplicated against the pre-download render, so wait until every
  # catalog file has matching cache metadata and force one idempotent apply.
  # The Fastfetch hook additionally needs a mutable strict-JSON root on a clean
  # profile; this bootstrap creates it once and never rewrites an existing file.
  applyCommunityThemes = pkgs.writeShellScript "apply-noctalia-community-themes" ''
    set -eu

    bat_config=${lib.escapeShellArg "${config.xdg.configHome}/bat/config"}
    bat_mapping=${lib.escapeShellArg "--map-syntax=${config.xdg.configHome}/ghostty/config:Ghostty Config"}
    if [ -L "$bat_config" ] || { [ -e "$bat_config" ] && [ ! -f "$bat_config" ]; }; then
      echo "Bat config is not a mutable regular file; its community hook may be degraded" >&2
    else
      if [ ! -e "$bat_config" ]; then
        ${lib.getExe' pkgs.coreutils "mkdir"} -p -- "$(${lib.getExe' pkgs.coreutils "dirname"} "$bat_config")"
        umask 077
        ${lib.getExe' pkgs.coreutils "touch"} "$bat_config"
      fi
      if ! ${lib.getExe' pkgs.gnugrep "grep"} -Fqx -- "$bat_mapping" "$bat_config"; then
        if [ -s "$bat_config" ] && [ -n "$(${lib.getExe' pkgs.coreutils "tail"} -c 1 "$bat_config")" ]; then
          ${lib.getExe' pkgs.coreutils "printf"} '\n' >> "$bat_config"
        fi
        ${lib.getExe' pkgs.coreutils "printf"} '%s\n' "$bat_mapping" >> "$bat_config"
      fi
    fi

    # Retire only the exact legacy leaf generated by the removed local
    # Vesktop template. Without a cached community replacement, leaving that
    # partial CSS selected would preserve the broken appearance indefinitely.
    vesktop_theme=${lib.escapeShellArg "${config.xdg.configHome}/vesktop/themes/noctalia.theme.css"}
    legacy_vesktop_marker='@description Palette projection owned by Noctalia and selected by Home Manager.'
    if [ -f "$vesktop_theme" ] && [ ! -L "$vesktop_theme" ] \
      && ${lib.getExe' pkgs.gnugrep "grep"} -Fq -- "$legacy_vesktop_marker" "$vesktop_theme"; then
      ${lib.getExe' pkgs.coreutils "rm"} -f -- "$vesktop_theme"
    fi

    fastfetch_config=${lib.escapeShellArg "${config.xdg.configHome}/fastfetch/config.jsonc"}
    if [ -L "$fastfetch_config" ] || { [ -e "$fastfetch_config" ] && [ ! -f "$fastfetch_config" ]; }; then
      echo "Fastfetch config is not a mutable regular file; only its community hook may be degraded" >&2
    elif [ ! -e "$fastfetch_config" ]; then
      ${lib.getExe' pkgs.coreutils "mkdir"} -p -- "$(${lib.getExe' pkgs.coreutils "dirname"} "$fastfetch_config")"
      umask 077
      ${lib.getExe' pkgs.coreutils "printf"} '{}\n' > "$fastfetch_config"
    fi

    attempts=0
    while [ "$attempts" -lt 90 ]; do
      if ${lib.getExe pkgs.python3} ${lib.escapeShellArg (toString communityCacheReady)} \
        ${lib.escapeShellArg communityTemplateDirectory} \
        ${lib.escapeShellArgs communityThemeIds}; then
        if ${lib.escapeShellArg noctalia} msg templates-apply >/dev/null 2>&1; then
          exit 0
        fi
      fi
      attempts=$((attempts + 1))
      ${lib.getExe' pkgs.coreutils "sleep"} 1
    done

    echo "Noctalia community templates were not ready after 90 seconds; cached themes remain usable" >&2
    exit 0
  '';
in
{
  wayland.windowManager.niri = {
    enable = true;

    settings = {
      environment = {
        NIXOS_OZONE_WL = "1";
        QT_QPA_PLATFORM = "wayland";
        QT_IM_MODULE = "";
        QT_IM_MODULES = "wayland;fcitx";
        XMODIFIERS = "@im=fcitx";
      };

      output = {
        _args = [ "eDP-1" ];
        scale = 1;
      };

      spawn-at-startup = [
        [ (toString noctaliaLauncher) ]
        [ (toString applyCommunityThemes) ]
        [ niriusd ]
      ];

      input = {
        mouse.accel-profile = "flat";
        touchpad.natural-scroll = [ ];
        trackpoint.accel-profile = "flat";
      };

      prefer-no-csd = true;

      layout = {
        default-column-width.proportion = 0.75;
        gaps = 20;

        preset-column-widths._children = [
          { proportion = 0.75; }
          { proportion = 0.5; }
        ];

        focus-ring = {
          on = [ ];
          width = 3;
        };

        border.off = [ ];
        shadow.on = [ ];
        always-center-single-column = true;
        center-focused-column = "on-overflow";
        empty-workspace-above-first = true;
        background-color = "transparent";

        tab-indicator = {
          hide-when-single-tab = true;
          length._props.total-proportion = 1.0;
          gaps-between-tabs = 8.0;
          corner-radius = 16.0;
          position = "left";
          width = 8.0;
        };
      };

      window-rule = [
        {
          match = [ ];
          geometry-corner-radius = 20;
          clip-to-geometry = true;
        }
        {
          match._props.is-focused = true;
          opacity = 1.0;
        }
        {
          match._props.is-focused = false;
          opacity = 0.9;
        }
      ];

      layer-rule = [
        {
          match._props.namespace = "^noctalia-overview.*";
          place-within-backdrop = true;
        }
      ];

      overview.workspace-shadow.off = [ ];

      binds = {
        "Mod+Return".spawn = [
          ghostty
          "+new-window"
        ];
        "Mod+E".spawn = [
          ghostty
          "-e"
          yazi
        ];

        "Mod+Space".spawn = [
          noctalia
          "msg"
          "panel-toggle"
          "launcher"
        ];
        "Mod+S".spawn = [
          noctalia
          "msg"
          "panel-toggle"
          "control-center"
        ];
        "Mod+Comma".spawn = [
          noctalia
          "msg"
          "settings-toggle"
        ];
        "Mod+Escape".spawn = [
          noctalia
          "msg"
          "session"
          "lock"
        ];
        "Mod+Shift+Escape".spawn = [
          noctalia
          "msg"
          "session"
          "lock-and-suspend"
        ];
        "Mod+Tab".toggle-overview = [ ];

        Print.screenshot = [ ];
        "Ctrl+Print".screenshot-screen = [ ];
        "Alt+Print".screenshot-window = [ ];

        XF86AudioRaiseVolume = {
          _props."allow-when-locked" = true;
          spawn = [
            wpctl
            "set-volume"
            "@DEFAULT_AUDIO_SINK@"
            "5%+"
            "--limit"
            "1.0"
          ];
        };
        XF86AudioLowerVolume = {
          _props."allow-when-locked" = true;
          spawn = [
            wpctl
            "set-volume"
            "@DEFAULT_AUDIO_SINK@"
            "5%-"
          ];
        };
        XF86AudioMute = {
          _props."allow-when-locked" = true;
          spawn = [
            wpctl
            "set-mute"
            "@DEFAULT_AUDIO_SINK@"
            "toggle"
          ];
        };
        XF86AudioMicMute = {
          _props."allow-when-locked" = true;
          spawn = [
            wpctl
            "set-mute"
            "@DEFAULT_AUDIO_SOURCE@"
            "toggle"
          ];
        };
        XF86MonBrightnessUp = {
          _props."allow-when-locked" = true;
          spawn = [
            brightnessctl
            "set"
            "5%+"
          ];
        };
        XF86MonBrightnessDown = {
          _props."allow-when-locked" = true;
          spawn = [
            brightnessctl
            "set"
            "5%-"
          ];
        };
        XF86AudioPlay = {
          _props."allow-when-locked" = true;
          spawn = [
            playerctl
            "play-pause"
          ];
        };
        XF86AudioNext = {
          _props."allow-when-locked" = true;
          spawn = [
            playerctl
            "next"
          ];
        };
        XF86AudioPrev = {
          _props."allow-when-locked" = true;
          spawn = [
            playerctl
            "previous"
          ];
        };

        "Mod+Q".close-window = [ ];
        "Mod+F".maximize-column = [ ];
        "Mod+Shift+F".fullscreen-window = [ ];
        "Mod+G".switch-focus-between-floating-and-tiling = [ ];
        "Mod+Shift+G".toggle-window-floating = [ ];
        "Mod+C".center-column = [ ];
        "Mod+R".switch-preset-window-width = [ ];

        "Mod+H".focus-column-left = [ ];
        "Mod+L".focus-column-right = [ ];
        "Mod+K".focus-window-or-workspace-up = [ ];
        "Mod+J".focus-window-or-workspace-down = [ ];

        "Mod+Shift+H".consume-or-expel-window-left = [ ];
        "Mod+Shift+L".consume-or-expel-window-right = [ ];
        "Mod+Shift+K".move-window-up-or-to-workspace-up = [ ];
        "Mod+Shift+J".move-window-down-or-to-workspace-down = [ ];

        "Mod+Ctrl+H".move-column-left = [ ];
        "Mod+Ctrl+L".move-column-right = [ ];
        "Mod+Ctrl+K".move-column-to-workspace-up = [ ];
        "Mod+Ctrl+J".move-column-to-workspace-down = [ ];

        "Mod+1".focus-workspace = 1;
        "Mod+2".focus-workspace = 2;
        "Mod+3".focus-workspace = 3;
        "Mod+4".focus-workspace = 4;
        "Mod+5".focus-workspace = 5;
        "Mod+6".focus-workspace = 6;
        "Mod+7".focus-workspace = 7;
        "Mod+8".focus-workspace = 8;
        "Mod+9".focus-workspace = 9;
        "Mod+0".focus-workspace = 10;

        "Mod+Shift+1".move-column-to-workspace = 1;
        "Mod+Shift+2".move-column-to-workspace = 2;
        "Mod+Shift+3".move-column-to-workspace = 3;
        "Mod+Shift+4".move-column-to-workspace = 4;
        "Mod+Shift+5".move-column-to-workspace = 5;
        "Mod+Shift+6".move-column-to-workspace = 6;
        "Mod+Shift+7".move-column-to-workspace = 7;
        "Mod+Shift+8".move-column-to-workspace = 8;
        "Mod+Shift+9".move-column-to-workspace = 9;
        "Mod+Shift+0".move-column-to-workspace = 10;
      };
    };
  };

  xdg.configFile = {
    "systemd/user/${ghosttyService}.d/50-nixconf-session.conf".text = ''
      [Unit]
      After=graphical-session.target
      PartOf=graphical-session.target

      [Service]
      Environment="SSH_AUTH_SOCK=${config.home.homeDirectory}/.1password/agent.sock"
      Environment="STARSHIP_CONFIG=${config.programs.starship.configPath}"
    '';

    "systemd/user/graphical-session.target.wants/${ghosttyService}".source =
      "${config.programs.ghostty.package}/share/systemd/user/${ghosttyService}";
  };

  programs = {
    noctalia = {
      enable = true;
      systemd.enable = false;
      settings = {
        shell = {
          launch_apps_as_systemd_services = false;
          polkit_agent = true;
        };
        notification.enable_daemon = true;
        lockscreen = {
          enabled = true;
          # Keep the compositor lock and suspend in one ordered transaction.
          # Noctalia releases its logind delay inhibitor after ext-session-lock.
          lock_before_suspend = true;
        };
        idle = {
          pre_action_fade_seconds = 2.0;
          behavior_order = [
            "lock"
            "screen-off"
          ];
          behavior = {
            lock = {
              enabled = true;
              timeout = 600;
              action = "lock";
            };
            screen-off = {
              enabled = true;
              timeout = 660;
              action = "screen_off";
            };
          };
        };
      };
    };

    ghostty = {
      enable = true;
      systemd.enable = true;

      settings = {
        # Remote OSC 52 writes are allowed; reads require an explicit prompt.
        # This is the terminal-side half of Orion's Helix clipboard provider.
        clipboard-read = "ask";
        clipboard-write = "allow";
        quit-after-last-window-closed = false;

        window-padding-x = 12;
        window-padding-y = 12;
        window-padding-balance = true;
      };
    };
  };
}
