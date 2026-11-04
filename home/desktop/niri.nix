{
  appearance,
  niriFloatCtlPackage,
  niriPackage,
  niriWindowRules,
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  brightnessctl = lib.getExe pkgs.brightnessctl;
  ghostty = lib.getExe config.programs.ghostty.package;
  luciole = lib.getExe config.programs.luciole.package;
  niriusPackage = pkgs.nirius.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./nirius-scratchpad-id-and-hide.patch ];
  });
  niriusd = lib.getExe' niriusPackage "niriusd";
  niriBin = lib.getExe niriPackage;
  # Carry pip-hide locally while testing the Mod+W keymap in megamerge before
  # pushing exp/pip-hide to the public niri-float-ctl repository.
  niriFloatCtlPatched = niriFloatCtlPackage.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./niri-float-ctl-pip-hide.patch ];
  });
  niriFloatCtlBin = lib.getExe niriFloatCtlPatched;
  noctalia = lib.getExe config.programs.noctalia.package;
  playerctl = lib.getExe pkgs.playerctl;
  wlrWhichKey = lib.getExe pkgs.wlr-which-key;
  wpctl = lib.getExe' pkgs.wireplumber "wpctl";
  pushToTalk = pkgs.writeShellApplication {
    name = "niri-push-to-talk";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.util-linux
    ];
    text = ''
      if [ "$#" -ne 1 ]; then
        printf 'Usage: niri-push-to-talk <press|release>\n' >&2
        exit 2
      fi
      action="$1"
      case "$action" in
        press|release) ;;
        *)
          printf 'Usage: niri-push-to-talk <press|release>\n' >&2
          exit 2
          ;;
      esac

      wpctl_bin=${lib.escapeShellArg wpctl}
      runtime_root="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      state_dir="$runtime_root/niri-push-to-talk"

      resolve_default_source_id() {
        local output="" first_line=""
        if ! output="$("$wpctl_bin" inspect @DEFAULT_AUDIO_SOURCE@ 2>/dev/null)"; then
          return 1
        fi
        first_line="''${output%%$'\n'*}"
        if [[ "$first_line" =~ ^id[[:space:]]+([0-9]+), ]]; then
          printf '%s\n' "''${BASH_REMATCH[1]}"
          return 0
        fi
        return 1
      }

      if [ -L "$state_dir" ]; then
        if [ "$action" = "release" ]; then
          exec "$wpctl_bin" set-mute @DEFAULT_AUDIO_SOURCE@ 1
        fi
        printf 'niri-push-to-talk: refusing symlinked state directory: %s\n' "$state_dir" >&2
        exit 1
      fi
      install -d -m 0700 "$state_dir"
      state_file="$state_dir/active-source"
      lock_file="$state_dir/lock"

      exec 9>"$lock_file"
      flock 9

      recorded=""
      if [ -f "$state_file" ] && [ ! -L "$state_file" ]; then
        IFS= read -r recorded < "$state_file" || true
        if [[ ! "$recorded" =~ ^[0-9]+$ ]]; then
          recorded=""
        fi
      fi

      if [ "$action" = "press" ]; then
        target=""
        if target="$(resolve_default_source_id)"; then
          if [ -n "$recorded" ] && [ "$recorded" != "$target" ]; then
            "$wpctl_bin" set-mute "$recorded" 1 2>/dev/null || true
          fi
          tmp_file="$state_file.tmp.$$"
          printf '%s\n' "$target" > "$tmp_file"
          mv -fT "$tmp_file" "$state_file"
          "$wpctl_bin" set-mute "$target" 0
        else
          # Fail closed rather than unmuting an untracked default source that could
          # remain live if the default switches before release (including while locked).
          if [ -n "$recorded" ]; then
            if "$wpctl_bin" set-mute "$recorded" 1 2>/dev/null; then
              rm -f "$state_file"
            fi
          fi
          printf 'niri-push-to-talk: refusing to unmute unresolvable default audio source\n' >&2
          exit 1
        fi
      else
        if [ -n "$recorded" ]; then
          if "$wpctl_bin" set-mute "$recorded" 1; then
            rm -f "$state_file"
          else
            # Keep the recorded ID for retry while still muting the current default.
            "$wpctl_bin" set-mute @DEFAULT_AUDIO_SOURCE@ 1 || true
            exit 1
          fi
        else
          "$wpctl_bin" set-mute @DEFAULT_AUDIO_SOURCE@ 1
        fi
      fi
    '';
  };
in
{
  home.packages = [
    niriFloatCtlPatched
    niriusPackage
  ];

  wayland.windowManager.niri = {
    enable = true;
    package = niriPackage;

    settings = {
      spawn-at-startup = [ [ niriusd ] ];
      cursor = {
        xcursor-theme = appearance.cursor.name;
        xcursor-size = appearance.cursor.size;
      };

      # The palette file is rendered after startup and remains watched.
      include = [
        { _args = [ "${niriWindowRules}/rules.kdl" ]; }
        {
          _args = [ "noctalia.kdl" ];
          _props.optional = true;
        }
      ];

      environment = {
        STARSHIP_CONFIG = config.programs.starship.configPath;
        NIXOS_OZONE_WL = "1";
        QT_QPA_PLATFORM = "wayland";
      };

      output = {
        _args = [ "eDP-1" ];
        scale = 1;
      };

      input = {
        # `kr(kr104)` is a US-compatible Korean layout with physical right
        # Alt as the dedicated Hangul key (and right Ctrl as Hanja).
        keyboard.xkb = {
          layout = "kr";
          variant = "kr104";
        };
        mouse.accel-profile = "flat";
        touchpad.tap = [ ];
        touchpad.natural-scroll = [ ];
        trackpoint.accel-profile = "flat";
      };

      prefer-no-csd = true;
      hotkey-overlay.skip-at-startup = [ ];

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
          # CSD clients can otherwise get a solid focus-ring rectangle behind
          # their transparent content, hiding the wallpaper and tinting colors.
          draw-border-with-background = false;
          background-effect.blur = true;
          popups.background-effect.blur = true;
          opacity = 0.86;
        }
        {
          # Keep the workspace's active window steady while a launcher has focus.
          match._props.is-active = true;
          opacity = 0.94;
        }
        {
          match._props.is-floating = true;
          opacity = 0.92;
        }
        {
          match._props = {
            is-active = true;
            is-floating = true;
          };
          opacity = 0.96;
        }
        {
          # PiP opens compact in the bottom-right corner without stealing focus
          # and remains readable while another window has focus. Keep this after
          # the appearance rules so they cannot fade the video.
          match._props = {
            app-id = "(firefox|zen)$";
            title = "^(Picture-in-Picture|화면 속 화면)$";
          };
          open-floating = true;
          open-focused = false;
          default-floating-position._props = {
            x = 20;
            y = 20;
            relative-to = "bottom-right";
          };
          default-column-width.proportion = 0.25;
          default-window-height.proportion = 0.25;
          opacity = 1.0;
        }
      ];

      layer-rule = [
        {
          # Noctalia supplies shaped blur regions through ext-background-effect.
          # Forcing blur also covers its transparent fullscreen click shield.
          exclude._props.namespace = "^noctalia($|-)";
          background-effect.blur = true;
          popups.background-effect.blur = true;
        }
        {
          match._props.namespace = "^noctalia($|-)";
          # Blur the actual scene below the shell, without replacing it with
          # wallpaper. Leave blur unset to preserve the client-supplied regions.
          background-effect.xray = false;
          popups.background-effect.xray = false;
        }
        {
          match._props.namespace = "^noctalia-backdrop$";
          place-within-backdrop = true;
        }
      ];

      # An explicit list replaces the native MRU defaults, including Super+Tab.
      # Keep recency on Alt; Super+Tab is exclusively the overview.
      recent-windows.binds = {
        "Alt+Tab".next-window = [ ];
        "Alt+Shift+Tab".previous-window = [ ];
        "Alt+grave".next-window._props.filter = "app-id";
        "Alt+Shift+grave".previous-window._props.filter = "app-id";
      };

      binds = {
        "Mod+Return"._props = {
          repeat = false;
          hotkey-overlay-title = "Open a new terminal";
        };
        "Mod+Return".spawn = [
          ghostty
          "+new-window"
        ];
        "Mod+E"._props = {
          repeat = false;
          hotkey-overlay-title = "Open the file manager";
        };
        "Mod+E".spawn = [ luciole ];

        "Mod+Space"._props = {
          repeat = false;
          hotkey-overlay-title = "Toggle the application launcher";
        };
        "Mod+Space".spawn = [
          noctalia
          "msg"
          "panel-toggle"
          "launcher"
        ];
        "Mod+S"._props = {
          repeat = false;
          hotkey-overlay-title = "Toggle the control center";
        };
        "Mod+S".spawn = [
          noctalia
          "msg"
          "panel-toggle"
          "control-center"
        ];
        "Mod+Comma"._props = {
          repeat = false;
          hotkey-overlay-title = "Toggle shell settings";
        };
        "Mod+Comma".spawn = [
          noctalia
          "msg"
          "settings-toggle"
        ];
        "Mod+Escape"._props = {
          repeat = false;
          hotkey-overlay-title = "Lock the session";
        };
        "Mod+Escape".spawn = [
          noctalia
          "msg"
          "session"
          "lock"
        ];
        "Mod+Shift+Escape"._props = {
          repeat = false;
          hotkey-overlay-title = "Lock and suspend";
        };
        "Mod+Shift+Escape".spawn = [
          noctalia
          "msg"
          "session"
          "lock-and-suspend"
        ];
        Mod = {
          release.toggle-overview = [ ];
        };
        "Mod+Tab" = {
          _props.repeat = false;
          toggle-overview = [ ];
        };
        "Mod+W" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Open window / float / PiP / system leader menu";
          };
          spawn = [ wlrWhichKey ];
        };
        "Mod+Shift+Slash" = {
          _props.repeat = false;
          show-hotkey-overlay = [ ];
        };
        "Mod+Ctrl+Escape" = {
          _props = {
            repeat = false;
            allow-inhibiting = false;
            hotkey-overlay-title = "Toggle application shortcut inhibition";
          };
          toggle-keyboard-shortcuts-inhibit = [ ];
        };

        Print = {
          _props.repeat = false;
          screenshot = [ ];
        };
        "Ctrl+Print" = {
          _props.repeat = false;
          screenshot-screen = [ ];
        };
        "Alt+Print" = {
          _props.repeat = false;
          screenshot-window = [ ];
        };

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
          _props.repeat = false;
          _props."allow-when-locked" = true;
          spawn = [
            wpctl
            "set-mute"
            "@DEFAULT_AUDIO_SINK@"
            "toggle"
          ];
        };
        XF86AudioMicMute = {
          _props.repeat = false;
          _props."allow-when-locked" = true;
          spawn = [
            wpctl
            "set-mute"
            "@DEFAULT_AUDIO_SOURCE@"
            "toggle"
          ];
        };
        "Mod+V" = {
          _props = {
            repeat = false;
            "allow-when-locked" = true;
            hotkey-overlay-title = "Push-to-talk (hold to unmute mic)";
          };
          press.spawn = [
            (lib.getExe pushToTalk)
            "press"
          ];
          release.spawn = [
            (lib.getExe pushToTalk)
            "release"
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
          _props.repeat = false;
          _props."allow-when-locked" = true;
          spawn = [
            playerctl
            "play-pause"
          ];
        };
        XF86AudioNext = {
          _props.repeat = false;
          _props."allow-when-locked" = true;
          spawn = [
            playerctl
            "next"
          ];
        };
        XF86AudioPrev = {
          _props.repeat = false;
          _props."allow-when-locked" = true;
          spawn = [
            playerctl
            "previous"
          ];
        };

        "Mod+Q" = {
          _props.repeat = false;
          close-window = [ ];
        };
        "Mod+F" = {
          _props.repeat = false;
          maximize-column = [ ];
        };
        "Mod+Shift+F" = {
          _props.repeat = false;
          fullscreen-window = [ ];
        };
        "Mod+M" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Toggle window maximization";
          };
          maximize-window-to-edges = [ ];
        };
        "Mod+T" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Toggle column split / tab display";
          };
          toggle-column-tabbed-display = [ ];
        };
        "Mod+C".center-window = [ ];
        "Mod+R" = {
          _props.repeat = false;
          switch-preset-window-width = [ ];
        };
        "Mod+Shift+R" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Cycle width presets backward";
          };
          switch-preset-window-width-back = [ ];
        };
        "Mod+Ctrl+R" = {
          _props.hotkey-overlay-title = "Restore automatic height allocation";
          reset-window-height = [ ];
        };

        # H/L: horizontal neighbours; J/K: window/workspace down/up; U/I: tiling/floating layer.
        # Arrows always name the physical monitor direction.
        "Mod+H".focus-column-left = [ ];
        "Mod+L".focus-column-right = [ ];
        "Mod+J".focus-window-or-workspace-down = [ ];
        "Mod+K".focus-window-or-workspace-up = [ ];
        "Mod+U" = {
          _props.repeat = false;
          focus-tiling = [ ];
        };
        "Mod+I" = {
          _props.repeat = false;
          focus-floating = [ ];
        };
        "Mod+Left".focus-monitor-left = [ ];
        "Mod+Right".focus-monitor-right = [ ];
        "Mod+Up".focus-monitor-up = [ ];
        "Mod+Down".focus-monitor-down = [ ];

        # Group membership is separate from position and tab presentation.
        # These actions have no effect in the floating layout.
        "Mod+BracketLeft" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Join / detach window toward the left column";
          };
          consume-or-expel-window-left = [ ];
        };
        "Mod+BracketRight" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Join / detach window toward the right column";
          };
          consume-or-expel-window-right = [ ];
        };
        "Mod+Ctrl+BracketLeft" = {
          _props.repeat = false;
          swap-window-left = [ ];
        };
        "Mod+Ctrl+BracketRight" = {
          _props.repeat = false;
          swap-window-right = [ ];
        };

        # Ctrl rearranges the native unit: columns/windows in tiling, window
        # coordinates in floating, and U/I layer moves.
        "Mod+Ctrl+H".move-column-left = [ ];
        "Mod+Ctrl+L".move-column-right = [ ];
        "Mod+Ctrl+J".move-window-down-or-to-workspace-down = [ ];
        "Mod+Ctrl+K".move-window-up-or-to-workspace-up = [ ];
        "Mod+Ctrl+U" = {
          _props.repeat = false;
          move-window-to-tiling = [ ];
        };
        "Mod+Ctrl+I" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Float window with default size and cascade";
          };
          spawn = [
            niriFloatCtlBin
            "float"
          ];
        };
        "Mod+Ctrl+Left".move-column-to-monitor-left = [ ];
        "Mod+Ctrl+Right".move-column-to-monitor-right = [ ];
        "Mod+Ctrl+Up".move-column-to-monitor-up = [ ];
        "Mod+Ctrl+Down".move-column-to-monitor-down = [ ];

        # Shift resizes the selected window natively (H/J/K/L) or transfers
        # only that window across monitors and workspaces.
        "Mod+Shift+H".set-window-width = "-10%";
        "Mod+Shift+L".set-window-width = "+10%";
        "Mod+Shift+J".set-window-height = "+10%";
        "Mod+Shift+K".set-window-height = "-10%";
        "Mod+Shift+Left".move-window-to-monitor-left = [ ];
        "Mod+Shift+Right".move-window-to-monitor-right = [ ];
        "Mod+Shift+Up".move-window-to-monitor-up = [ ];
        "Mod+Shift+Down".move-window-to-monitor-down = [ ];

        # Alt+J/K transfer directly to adjacent workspaces, bypassing intra-column
        # moves and floating Y-coordinate shifts. Use left Alt with kr104.
        "Mod+Alt+J".move-column-to-workspace-down = [ ];
        "Mod+Alt+K".move-column-to-workspace-up = [ ];
        "Mod+Alt+Shift+J".move-window-to-workspace-down = [ ];
        "Mod+Alt+Shift+K".move-window-to-workspace-up = [ ];

        # Ctrl+Shift moves the workspace itself.
        "Mod+Ctrl+Shift+K".move-workspace-up = [ ];
        "Mod+Ctrl+Shift+J".move-workspace-down = [ ];
        "Mod+Ctrl+Shift+Left".move-workspace-to-monitor-left = [ ];
        "Mod+Ctrl+Shift+Right".move-workspace-to-monitor-right = [ ];
        "Mod+Ctrl+Shift+Up".move-workspace-to-monitor-up = [ ];
        "Mod+Ctrl+Shift+Down".move-workspace-to-monitor-down = [ ];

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

        "Mod+Ctrl+1".move-column-to-workspace = 1;
        "Mod+Ctrl+2".move-column-to-workspace = 2;
        "Mod+Ctrl+3".move-column-to-workspace = 3;
        "Mod+Ctrl+4".move-column-to-workspace = 4;
        "Mod+Ctrl+5".move-column-to-workspace = 5;
        "Mod+Ctrl+6".move-column-to-workspace = 6;
        "Mod+Ctrl+7".move-column-to-workspace = 7;
        "Mod+Ctrl+8".move-column-to-workspace = 8;
        "Mod+Ctrl+9".move-column-to-workspace = 9;
        "Mod+Ctrl+0".move-column-to-workspace = 10;

        "Mod+Shift+1".move-window-to-workspace = 1;
        "Mod+Shift+2".move-window-to-workspace = 2;
        "Mod+Shift+3".move-window-to-workspace = 3;
        "Mod+Shift+4".move-window-to-workspace = 4;
        "Mod+Shift+5".move-window-to-workspace = 5;
        "Mod+Shift+6".move-window-to-workspace = 6;
        "Mod+Shift+7".move-window-to-workspace = 7;
        "Mod+Shift+8".move-window-to-workspace = 8;
        "Mod+Shift+9".move-window-to-workspace = 9;
        "Mod+Shift+0".move-window-to-workspace = 10;

        "Mod+Ctrl+Shift+1".move-workspace-to-index = 1;
        "Mod+Ctrl+Shift+2".move-workspace-to-index = 2;
        "Mod+Ctrl+Shift+3".move-workspace-to-index = 3;
        "Mod+Ctrl+Shift+4".move-workspace-to-index = 4;
        "Mod+Ctrl+Shift+5".move-workspace-to-index = 5;
        "Mod+Ctrl+Shift+6".move-workspace-to-index = 6;
        "Mod+Ctrl+Shift+7".move-workspace-to-index = 7;
        "Mod+Ctrl+Shift+8".move-workspace-to-index = 8;
        "Mod+Ctrl+Shift+9".move-workspace-to-index = 9;
        "Mod+Ctrl+Shift+0".move-workspace-to-index = 10;
      };
    };
  };

  programs.wlr-which-key = {
    enable = true;
    settings = {
      font = "${appearance.fonts.monospace} 12";
      background = "#181825e6";
      color = "#cdd6f4";
      border = "#89b4fa";
      separator = " ➜ ";
      border_width = 2;
      corner_r = 10;
      padding = 16;
      rows_per_column = 8;
      column_padding = 28;
      anchor = "center";
      inhibit_compositor_keyboard_shortcuts = true;
      auto_kbd_layout = true;
      menu = [
        {
          key = "f";
          desc = "Float window (default size + cascade)";
          cmd = "${niriFloatCtlBin} float";
        }
        {
          key = "t";
          desc = "Move window to tiling";
          cmd = "${niriBin} msg action move-window-to-tiling";
        }
        {
          key = "h";
          desc = "Hide / restore workspace floats";
          cmd = "${niriFloatCtlBin} float-hide";
        }
        {
          key = "s";
          desc = "Scratchpad toggle focused window";
          cmd = "${niriFloatCtlBin} scratchpad-toggle";
        }
        {
          key = "a";
          desc = "Scratchpad show / hide all";
          cmd = "${niriFloatCtlBin} scratchpad-hide";
        }
        {
          key = "p";
          desc = "PiP hide / restore";
          cmd = "${niriFloatCtlBin} pip-hide";
        }
        {
          key = "w";
          desc = "Window / column layout";
          submenu = [
            {
              key = "c";
              desc = "Center window";
              cmd = "${niriBin} msg action center-window";
            }
            {
              key = "m";
              desc = "Maximize window to edges";
              cmd = "${niriBin} msg action maximize-window-to-edges";
            }
            {
              key = "t";
              desc = "Toggle tabbed column display";
              cmd = "${niriBin} msg action toggle-column-tabbed-display";
            }
            {
              key = "r";
              desc = "Reset window height";
              cmd = "${niriBin} msg action reset-window-height";
            }
          ];
        }
        {
          key = "x";
          desc = "System / session";
          submenu = [
            {
              key = "l";
              desc = "Lock session";
              cmd = "${noctalia} msg session lock";
            }
            {
              key = "s";
              desc = "Lock and suspend";
              cmd = "${noctalia} msg session lock-and-suspend";
            }
            {
              key = "c";
              desc = "Toggle control center";
              cmd = "${noctalia} msg panel-toggle control-center";
            }
            {
              key = "k";
              desc = "Show Niri hotkey overlay";
              cmd = "${niriBin} msg action show-hotkey-overlay";
            }
            {
              key = "i";
              desc = "Toggle shortcut inhibition";
              cmd = "${niriBin} msg action toggle-keyboard-shortcuts-inhibit";
            }
          ];
        }
      ];
    };
  };

  programs.noctalia.settings.theme.templates.user.nix_niri = {
    enabled = true;
    input_path = "${noctaliaTemplateDirectory}/niri/niri.kdl";
    output_path = "${config.xdg.configHome}/niri/noctalia.kdl";
    index = 500;
  };
}
