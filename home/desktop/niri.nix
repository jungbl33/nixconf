{
  appearance,
  niriFloatCtlPackage,
  niriPackage,
  niriWindowRules,
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  # Stable user-profile paths keep wlr-which-key/config.yaml decoupled from
  # large desktop app closures (Electron, Zed, Zen, Aven) while staying
  # independent of ambient PATH.
  profileBin = "${config.home.profileDirectory}/bin";
  aercOpenMail = "${profileBin}/aerc-open-mail";
  beeper = "${profileBin}/${pkgs.beeper.meta.mainProgram}";
  brightnessctl = lib.getExe pkgs.brightnessctl;
  ghostty = lib.getExe config.programs.ghostty.package;
  ghosttyProfile = "${profileBin}/${config.programs.ghostty.package.meta.mainProgram}";
  luciole = lib.getExe config.programs.luciole.package;
  obsidian = "${profileBin}/${config.programs.obsidian.package.meta.mainProgram}";
  zeditor = "${profileBin}/${config.programs.zed-editor.package.meta.mainProgram}";
  niriusPackage = pkgs.nirius.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./nirius-scratchpad-id-and-hide.patch ];
  });
  niriusd = lib.getExe' niriusPackage "niriusd";
  niriBin = lib.getExe niriPackage;
  # Carry the v3 PiP/float/active-window work locally while testing in megamerge
  # before pushing exp/pip-hide to the public niri-float-ctl repository.
  niriFloatCtlPatched = niriFloatCtlPackage.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./niri-float-ctl-v3.patch ];
  });
  niriFloatCtlBin = lib.getExe niriFloatCtlPatched;
  noctalia = lib.getExe config.programs.noctalia.package;
  playerctl = lib.getExe pkgs.playerctl;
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
  # Drop these once upstream handles keyboard focus loss, forgives the Super
  # key that opened the menu, and can group several keys into one row.
  wlrWhichKeyPackage = pkgs.wlr-which-key.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./wlr-which-key-v3.patch ];
  });
  # Noctalia renders only the three live theme colors; niri-which-key combines
  # them with the Nix-store menu YAML so switches never serve stale menus.
  whichKeyColorsTemplate = pkgs.writeText "wlr-which-key-colors.yaml" ''
    background: "{{colors.surface.default.hex}}e6"
    color: "{{colors.on_surface.default.hex}}"
    border: "{{colors.primary.default.hex}}"
  '';
  whichKey = pkgs.writeShellApplication {
    name = "niri-which-key";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.util-linux
    ];
    text = ''
      runtime_root="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      config_home="''${XDG_CONFIG_HOME:-$HOME/.config}"
      display="''${WAYLAND_DISPLAY:-wayland-0}"
      state_dir="$runtime_root/niri-which-key"
      if [ -L "$state_dir" ]; then
        printf 'niri-which-key: refusing symlinked state directory: %s\n' "$state_dir" >&2
        exit 1
      fi
      install -d -m 0700 "$state_dir"
      pid_file="$state_dir/''${display##*/}.pid"
      key_file="$state_dir/''${display##*/}.key"
      lock_file="$state_dir/''${display##*/}.lock"
      runtime_cfg="$state_dir/''${display##*/}.yaml"
      if [ -L "$pid_file" ] || [ -L "$key_file" ] || [ -L "$lock_file" ] || [ -L "$runtime_cfg" ]; then
        printf 'niri-which-key: refusing symlinked state file in %s\n' "$state_dir" >&2
        exit 1
      fi

      # Pressing the same menu key closes the open menu (toggle); pressing a
      # different menu key replaces it. The lock covers only this handover so
      # launched applications never inherit it.
      exec 9>"$lock_file"
      flock 9

      previous=""
      if [ -f "$pid_file" ] && [ ! -L "$pid_file" ]; then
        IFS= read -r previous < "$pid_file" || true
      fi
      previous_key=""
      if [ -f "$key_file" ] && [ ! -L "$key_file" ]; then
        IFS= read -r previous_key < "$key_file" || true
      fi
      current_key="$*"

      # The PID may belong to an unrelated process by now. It is still this
      # wrapper if the previous launch has not reached its final exec yet.
      is_previous_menu() {
        local comm=""
        [[ "$previous" =~ ^[0-9]+$ ]] && [ -O "/proc/$previous" ] || return 1
        IFS= read -r comm 2>/dev/null < "/proc/$previous/comm" || return 1
        [ "$comm" = "wlr-which-key" ] || [ "$comm" = "niri-which-key" ]
      }

      if is_previous_menu; then
        kill -TERM "$previous" 2>/dev/null || true
        for _ in {1..50}; do
          is_previous_menu || break
          sleep 0.01
        done
        if is_previous_menu; then
          kill -KILL "$previous" 2>/dev/null || true
        fi
        if [ "$previous_key" = "$current_key" ]; then
          rm -f "$pid_file" "$key_file"
          exit 0
        fi
      fi

      tmp_pid="$pid_file.tmp.$$"
      printf '%s\n' "$$" > "$tmp_pid"
      mv -fT "$tmp_pid" "$pid_file"

      tmp_key="$key_file.tmp.$$"
      printf '%s\n' "$current_key" > "$tmp_key"
      mv -fT "$tmp_key" "$key_file"

      base_cfg="$config_home/wlr-which-key/config.yaml"
      colors_file="$config_home/wlr-which-key/noctalia-colors.yaml"
      use_runtime_cfg=0
      if [ -f "$colors_file" ] && [ ! -L "$colors_file" ] && [ -r "$base_cfg" ]; then
        if [ "$(grep -Ec '^(background|color|border): "#[0-9a-fA-F]{6,8}"$' "$colors_file")" -eq 3 ] \
          && grep -Eq '^background: "#[0-9a-fA-F]{6,8}"$' "$colors_file" \
          && grep -Eq '^color: "#[0-9a-fA-F]{6,8}"$' "$colors_file" \
          && grep -Eq '^border: "#[0-9a-fA-F]{6,8}"$' "$colors_file"; then
          tmp_cfg="$runtime_cfg.tmp.$$"
          {
            grep -Ev '^(background|color|border):' "$base_cfg" || true
            grep -E '^(background|color|border): "#[0-9a-fA-F]{6,8}"$' "$colors_file"
          } > "$tmp_cfg"
          mv -fT "$tmp_cfg" "$runtime_cfg"
          use_runtime_cfg=1
        fi
      fi

      exec 9>&-
      if [ "$use_runtime_cfg" -eq 1 ]; then
        exec ${lib.getExe wlrWhichKeyPackage} "$runtime_cfg" "$@"
      fi
      exec ${lib.getExe wlrWhichKeyPackage} "$@"
    '';
  };
  whichKeyCapture = pkgs.writeShellApplication {
    name = "niri-which-key-capture";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      if [ "$#" -eq 0 ]; then
        printf 'Usage: niri-which-key-capture <command> [argument...]\n' >&2
        exit 2
      fi

      now_us() { printf '%s\n' "''${EPOCHREALTIME//[!0-9]/}"; }
      deadline=$(($(now_us) + 500000))

      # The menu starts its command before it closes. Wait until the compositor
      # has dropped the menu so that it cannot end up in the capture.
      while true; do
        if ! menu_open="$(
          timeout 0.5 ${niriBin} msg -j layers \
            | jq 'any(.[]; .namespace == "wlr_which_key")'
        )"; then
          printf 'niri-which-key-capture: could not list layer surfaces\n' >&2
          exit 1
        fi
        case "$menu_open" in
          false) exec "$@" ;;
          true) ;;
          *)
            printf 'niri-which-key-capture: unexpected layer surface list\n' >&2
            exit 1
            ;;
        esac
        if [ "$(now_us)" -ge "$deadline" ]; then
          printf 'niri-which-key-capture: the menu is still open\n' >&2
          exit 1
        fi
        sleep 0.01
      done
    '';
  };

  # Module arguments ignore function defaults, so read these directly: each
  # workstation module supplies its entry only where that feature is enabled.
  avenDesktopPackage = config._module.args.avenDesktopPackage or null;
  zenBrowserProgram = config._module.args.zenBrowserProgram or null;
  # Noctalia switches profiles through UPower's D-Bus name, which only TuneD's
  # PPD shim serves on these hosts.
  hasPowerProfiles =
    (osConfig.services.tuned.enable or false) && (osConfig.services.tuned.ppdSupport or false);

  # One canonical width scale drives default-column-width, preset-column-widths,
  # Resize 1-4, and tiled Reset so defaults and presets never drift apart.
  widthPresets = [
    {
      key = "1";
      proportion = 0.33333;
      pct = "33.333%";
    }
    {
      key = "2";
      proportion = 0.5;
      pct = "50%";
    }
    {
      key = "3";
      proportion = 0.66667;
      pct = "66.667%";
      default = true;
    }
    {
      key = "4";
      proportion = 1.0;
      pct = "100%";
    }
  ];
  defaultColumnWidth =
    lib.findSingle (w: w.default or false) (throw "widthPresets must mark a default width")
      (throw "widthPresets must mark exactly one default width")
      widthPresets;
  defaultColumnWidthPctNum = lib.removeSuffix "%" defaultColumnWidth.pct;

  # wlr-which-key and Niri's hotkey overlay parse labels as Pango markup and show
  # nothing at all for a string which is not valid markup.
  escapePango = lib.replaceStrings [ "&" "<" ">" ] [ "&amp;" "&lt;" "&gt;" ];

  niriAction = action: "${niriBin} msg action ${action}";
  noctaliaMsg = message: "${noctalia} msg ${message}";
  floatCtl = command: "${niriFloatCtlBin} --active-window ${command}";
  resetSizeCmd = floatCtl "reset --tiled-width ${defaultColumnWidthPctNum}";
  capture = command: "${lib.getExe whichKeyCapture} ${command}";

  run = key: desc: cmd: { inherit key desc cmd; };
  submenu = key: desc: entries: {
    inherit key desc;
    submenu = entries;
  };
  # Stays open. Only for keys that do something more when pressed again.
  sticky = entry: entry // { keep_open = true; };
  # One visible row for several keys: the first entry carries the row.
  group =
    label: entries:
    [ (lib.head entries // { inherit label; }) ]
    ++ map (entry: entry // { hidden = true; }) (lib.tail entries);
  # Closing is built in for Escape; the row makes it visible on sticky pages.
  done = group "Esc / Enter" [
    (run "Escape" "Done" "true")
    (run "Return" "Done" "true")
  ];
  corners =
    desc: target:
    group "q w / a s" (
      map sticky [
        (run "q" desc (floatCtl "corner ${target}tl"))
        (run "w" desc (floatCtl "corner ${target}tr"))
        (run "a" desc (floatCtl "corner ${target}bl"))
        (run "s" desc (floatCtl "corner ${target}br"))
      ]
    );
  monitorArrows =
    desc: action:
    group "← ↓ ↑ →" (
      map (direction: run direction desc (niriAction "${action}-${lib.toLower direction}")) [
        "Left"
        "Down"
        "Up"
        "Right"
      ]
    );
  # Two opposite directions in one sticky row, with silent H/J/K/L aliases.
  arrowPair =
    label: desc: first: second:
    group label (
      map sticky (
        lib.concatMap
          (
            direction:
            map (key: run key desc (niriAction direction.action)) [
              direction.key
              direction.alias
            ]
          )
          [
            first
            second
          ]
      )
    );
  horizontal =
    desc: left: right:
    arrowPair "← →" desc
      {
        key = "Left";
        alias = "h";
        action = left;
      }
      {
        key = "Right";
        alias = "l";
        action = right;
      };
  vertical =
    desc: up: down:
    arrowPair "↑ ↓" desc
      {
        key = "Up";
        alias = "k";
        action = up;
      }
      {
        key = "Down";
        alias = "j";
        action = down;
      };

  # Each branch is a page of the hub (Mod+Slash) and has its own direct
  # Mod+<key> binding.
  branches = [
    (submenu "a" "Apps" (
      [ (run "t" "Terminal (Ghostty)" "${ghosttyProfile} +new-window") ]
      ++ lib.optional (zenBrowserProgram != null) (
        run "b" "Browser (Zen)" "${profileBin}/${zenBrowserProgram}"
      )
      ++ [
        (run "e" "Editor (Zed)" zeditor)
        (run "f" "Files (Luciole)" luciole)
        (run "m" "Mail (aerc)" aercOpenMail)
        (run "c" "Chat (Beeper)" beeper)
        (run "n" "Notes (Obsidian)" obsidian)
      ]
      ++ lib.optional (avenDesktopPackage != null) (
        run "a" "Agenda (Aven)" "${profileBin}/${avenDesktopPackage.meta.mainProgram}"
      )
    ))
    (submenu "m" "Move" (
      horizontal "Column left / right" "move-column-left" "move-column-right"
      ++
        vertical "Window up / down" "move-window-up-or-to-workspace-up"
          "move-window-down-or-to-workspace-down"
      ++ group "[ ]" [
        (sticky (run "[" "Join / split column" (niriAction "consume-or-expel-window-left")))
        (sticky (run "]" "Join / split column" (niriAction "consume-or-expel-window-right")))
      ]
      ++ group ", ." [
        (sticky (run "," "Swap window left / right" (niriAction "swap-window-left")))
        (sticky (run "." "Swap window left / right" (niriAction "swap-window-right")))
      ]
      ++ [
        (run "t" "Toggle tabs / split" (niriAction "toggle-column-tabbed-display"))
        (run "n" "Send to new workspace" (niriAction "move-window-to-new-workspace-below"))
        (submenu "c" "Column" (
          monitorArrows "To monitor" "move-column-to-monitor"
          ++ group "Home / End" [
            (run "Home" "To first / last position" (niriAction "move-column-to-first"))
            (run "End" "To first / last position" (niriAction "move-column-to-last"))
          ]
          ++ group "PgUp / PgDn" [
            (sticky (run "Page_Up" "To workspace above / below" (niriAction "move-column-to-workspace-up")))
            (sticky (run "Page_Down" "To workspace above / below" (niriAction "move-column-to-workspace-down")))
          ]
          ++ group "1–9" (
            map (
              index: run (toString index) "To workspace" (niriAction "move-column-to-workspace ${toString index}")
            ) (lib.range 1 9)
          )
          ++ [ (run "n" "To new workspace below" (niriAction "move-column-to-new-workspace-below")) ]
          ++ done
        ))
        (submenu "w" "Workspace" (
          vertical "Reorder workspace" "move-workspace-up" "move-workspace-down"
          ++ group "← →" [
            (run "Left" "Send to left / right monitor" (niriAction "move-workspace-to-monitor-left"))
            (run "h" "Send to left / right monitor" (niriAction "move-workspace-to-monitor-left"))
            (run "Right" "Send to left / right monitor" (niriAction "move-workspace-to-monitor-right"))
            (run "l" "Send to left / right monitor" (niriAction "move-workspace-to-monitor-right"))
          ]
          ++ group "u / d" [
            (run "u" "Send to upper / lower monitor" (niriAction "move-workspace-to-monitor-up"))
            (run "d" "Send to upper / lower monitor" (niriAction "move-workspace-to-monitor-down"))
          ]
          ++ done
        ))
      ]
      ++ done
    ))
    (submenu "r" "Resize" (
      horizontal "Width ∓5%" "set-window-width -5%" "set-window-width +5%"
      ++ vertical "Height ∓5%" "set-window-height -5%" "set-window-height +5%"
      ++ group "1–4" (
        map (
          preset:
          sticky (run preset.key "Width ⅓ · ½ · ⅔* · full" (niriAction "set-window-width ${preset.pct}"))
        ) widthPresets
      )
      ++ [
        (run "f" "Fullscreen" (niriAction "fullscreen-window"))
        (run "w" "Windowed fullscreen" (niriAction "toggle-windowed-fullscreen"))
        (run "c" "Center window" (niriAction "center-window"))
        (run "r" "Reset size (⅔)" resetSizeCmd)
      ]
      ++ done
    ))
    (submenu "f" "Float" (
      [
        (run "f" "Float / tile" (floatCtl "toggle"))
        (run "Tab" "Focus floating ↔ tiled" (niriAction "switch-focus-between-floating-and-tiling"))
        (run "r" "Reset size" resetSizeCmd)
      ]
      ++ corners "↖ ↗ / ↙ ↘ Corner" ""
      ++ [
        (run "h" "Hide / show workspace floats" (floatCtl "float-hide"))
        (run "d" "Drawer open / close (global)" (floatCtl "scratchpad-hide"))
        (run "t" "Toggle window in drawer" (floatCtl "scratchpad-toggle"))
      ]
      ++ done
    ))
    (submenu "p" "PiP" (
      [ (run "r" "Reset size & bottom-right" (floatCtl "reset pip")) ]
      ++ corners "↖ ↗ / ↙ ↘ Corner, keep size" "pip "
      ++ [
        (run "h" "Hide / show PiP" (floatCtl "pip-hide"))
        (run "Tab" "Focus PiP ↔ work" (floatCtl "pip-focus"))
      ]
      ++ done
    ))
    (submenu "c" "Capture & Cast" [
      (run "a" "Area screenshot & annotate" (capture (noctaliaMsg "screenshot-region --annotate")))
      (run "w" "Window screenshot" (niriAction "screenshot-window"))
      (run "s" "Screen screenshot" (capture (niriAction "screenshot-screen")))
      (run "m" "Monitors (all)" (capture (noctaliaMsg "screenshot-fullscreen all")))
      (run "f" "Freeze screen & draw" (capture (noctaliaMsg "screenshot-annotate")))
      (run "d" "Draw live" (capture (noctaliaMsg "annotate")))
      (run "p" "Pick color" (capture (noctaliaMsg "color-pick")))
      (submenu "c" "Cast / screen share" [
        (run "w" "Cast window" (niriAction "set-dynamic-cast-window"))
        (run "m" "Cast monitor" (niriAction "set-dynamic-cast-monitor"))
        (run "x" "Clear target" (niriAction "clear-dynamic-cast-target"))
      ])
    ])
    (submenu "s" "System" [
      (run "c" "Clipboard history" (noctaliaMsg "panel-toggle clipboard"))
      (run "n" "Notifications" (noctaliaMsg "panel-toggle control-center notifications"))
      (run "q" "Quick settings (control center)" (noctaliaMsg "panel-toggle control-center"))
      (run "d" "Do Not Disturb" (noctaliaMsg "notification-dnd-toggle"))
      (run "k" "Keep awake" (noctaliaMsg "caffeine-toggle"))
      # Not "s": a double-tapped Mod+S must not suspend the machine.
      (run "z" "Sleep / suspend (Zzz)" (noctaliaMsg "session lock-and-suspend"))
      (run "p" "Power & session" (noctaliaMsg "panel-toggle session"))
      (submenu "m" "More" (
        [
          (run "w" "Wallpaper" (noctaliaMsg "panel-toggle wallpaper"))
          (run "d" "Dark / light theme" (noctaliaMsg "theme-mode-toggle"))
          (run "n" "Night light" (noctaliaMsg "nightlight-toggle"))
          (run "o" "Opacity solid / translucent" (niriAction "toggle-window-rule-opacity"))
          (run "t" "Touchpad" (niriAction "toggle-touchpad"))
        ]
        ++ lib.optional hasPowerProfiles (run "e" "Energy profile" (noctaliaMsg "power-cycle"))
        ++ [ (run "s" "Settings" (noctaliaMsg "settings-toggle")) ]
      ))
    ])
  ];
  hub = branches ++ [
    (run "?" "Direct shortcuts" (niriAction "show-hotkey-overlay"))
  ];
  renderEntry =
    entry:
    entry
    // {
      desc = escapePango (entry.desc + lib.optionalString (entry.keep_open or false) " ↻");
    }
    // lib.optionalAttrs (entry ? label) { label = escapePango entry.label; }
    // lib.optionalAttrs (entry ? submenu) { submenu = map renderEntry entry.submenu; };

  # Media keys stay usable on the lock screen, in a menu, and while a remote
  # desktop client inhibits shortcuts.
  mediaKey = repeat: command: {
    _props = {
      inherit repeat;
      allow-when-locked = true;
      allow-inhibiting = false;
      hotkey-overlay-title = null;
    };
    spawn = command;
  };
  withTitle =
    title: action:
    {
      _props.hotkey-overlay-title = if title == null then null else escapePango title;
    }
    // action;
  once =
    title: action:
    {
      _props = {
        repeat = false;
        hotkey-overlay-title = escapePango title;
      };
    }
    // action;
in
{
  home.packages = [
    niriFloatCtlPatched
    niriusPackage
    whichKey
    whichKeyCapture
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
        default-column-width.proportion = defaultColumnWidth.proportion;
        gaps = 20;

        preset-column-widths._children = map (w: { inherit (w) proportion; }) widthPresets;
        preset-window-heights._children = [
          { proportion = 0.33333; }
          { proportion = 0.5; }
          { proportion = 0.66667; }
          { proportion = 1.0; }
        ];

        focus-ring = {
          on = [ ];
          width = 3;
        };

        border.off = [ ];
        shadow = {
          on = [ ];
          # Match the quiet UI window cast (0 18px 40px rgb(0 0 0 / 0.30));
          # Niri scales inactive windows to 75% of color and leaves
          # draw-behind-window off so translucent blurred windows stay clear.
          softness = 40;
          spread = 0;
          offset._props = {
            x = 0;
            y = 18;
          };
          color = "#0000004d";
        };
        always-center-single-column = true;
        center-focused-column = "on-overflow";
        # Keep Mod+1 on the first real workspace.
        empty-workspace-above-first = false;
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

      # Critically damped and quick, so repeated moves settle without wobbling.
      animations.window-movement.spring._props = {
        damping-ratio = 1.0;
        stiffness = 1000;
        epsilon = 0.0001;
      };

      window-rule = [
        {
          match = [ ];
          geometry-corner-radius = 12;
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

      # An explicit list replaces the native MRU defaults, which would also
      # claim Super+Tab.
      recent-windows.binds = {
        "Alt+Tab".next-window = [ ];
        "Alt+Shift+Tab".previous-window = [ ];
        "Mod+grave".next-window._props.filter = "app-id";
        "Mod+Shift+grave".previous-window._props.filter = "app-id";
      };

      # Direct keys are for reflexes; everything else lives in the menus.
      # Shift always takes the window along.
      binds = {
        Mod.release.toggle-overview = [ ];
        "Mod+Space" = once "Application launcher" {
          spawn = [
            noctalia
            "msg"
            "panel-toggle"
            "launcher"
          ];
        };
        "Mod+Slash" = once "All commands" { spawn = [ (lib.getExe whichKey) ]; };

        "Mod+Return" = once "Terminal" {
          spawn = [
            ghostty
            "+new-window"
          ];
        };
        "Mod+Q" = once "Close window" { close-window = [ ]; };
        "Mod+Z" = once "Zoom column (maximize)" { maximize-column = [ ]; };
        "Mod+Escape" = once "Lock the session" {
          spawn = [
            noctalia
            "msg"
            "session"
            "lock"
          ];
        };
        Print = once "Screenshot" { screenshot = [ ]; };
        "Mod+Ctrl+Escape" = {
          _props = {
            repeat = false;
            allow-inhibiting = false;
            hotkey-overlay-title = "Toggle application shortcut inhibition";
          };
          toggle-keyboard-shortcuts-inhibit = [ ];
        };
        "Mod+V" = {
          _props = {
            repeat = false;
            "allow-when-locked" = true;
            hotkey-overlay-title = "Voice push-to-talk (hold)";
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

        "Mod+Page_Up" = withTitle "Workspace above" { focus-workspace-up = [ ]; };
        "Mod+Page_Down" = withTitle "Workspace below" { focus-workspace-down = [ ]; };
        "Mod+Tab" = once "Previous workspace" { focus-workspace-previous = [ ]; };

        # Without a cooldown one flick of the wheel crosses several workspaces.
        "Mod+WheelScrollDown" = {
          _props = {
            cooldown-ms = 150;
            hotkey-overlay-title = "Scroll workspaces";
          };
          focus-workspace-down = [ ];
        };
        "Mod+WheelScrollUp" = {
          _props = {
            cooldown-ms = 150;
            hotkey-overlay-title = null;
          };
          focus-workspace-up = [ ];
        };
        "Mod+Shift+WheelScrollDown" = {
          _props = {
            cooldown-ms = 100;
            hotkey-overlay-title = "Scroll columns";
          };
          focus-column-right = [ ];
        };
        "Mod+Shift+WheelScrollUp" = {
          _props = {
            cooldown-ms = 100;
            hotkey-overlay-title = null;
          };
          focus-column-left = [ ];
        };

        XF86AudioRaiseVolume = mediaKey true [
          wpctl
          "set-volume"
          "@DEFAULT_AUDIO_SINK@"
          "5%+"
          "--limit"
          "1.0"
        ];
        XF86AudioLowerVolume = mediaKey true [
          wpctl
          "set-volume"
          "@DEFAULT_AUDIO_SINK@"
          "5%-"
        ];
        XF86AudioMute = mediaKey false [
          wpctl
          "set-mute"
          "@DEFAULT_AUDIO_SINK@"
          "toggle"
        ];
        XF86AudioMicMute = mediaKey false [
          wpctl
          "set-mute"
          "@DEFAULT_AUDIO_SOURCE@"
          "toggle"
        ];
        XF86MonBrightnessUp = mediaKey true [
          brightnessctl
          "set"
          "5%+"
        ];
        XF86MonBrightnessDown = mediaKey true [
          brightnessctl
          "set"
          "5%-"
        ];
        XF86AudioPlay = mediaKey false [
          playerctl
          "play-pause"
        ];
        XF86AudioNext = mediaKey false [
          playerctl
          "next"
        ];
        XF86AudioPrev = mediaKey false [
          playerctl
          "previous"
        ];
      }
      //
        lib.concatMapAttrs
          (_: direction: {
            "Mod+${direction.arrow}" = withTitle "${direction.focusTitle} (or ${direction.letter})" {
              ${direction.focus} = [ ];
            };
            "Mod+${direction.letter}" = withTitle null { ${direction.focus} = [ ]; };
            "Mod+Shift+${direction.arrow}" = withTitle "${direction.moveTitle} (or ${direction.letter})" {
              ${direction.move} = [ ];
            };
            "Mod+Shift+${direction.letter}" = withTitle null { ${direction.move} = [ ]; };
          })
          {
            left = {
              arrow = "Left";
              letter = "H";
              focus = "focus-column-or-monitor-left";
              focusTitle = "Focus left";
              move = "move-column-left-or-to-monitor-left";
              moveTitle = "Move column left";
            };
            right = {
              arrow = "Right";
              letter = "L";
              focus = "focus-column-or-monitor-right";
              focusTitle = "Focus right";
              move = "move-column-right-or-to-monitor-right";
              moveTitle = "Move column right";
            };
            up = {
              arrow = "Up";
              letter = "K";
              focus = "focus-window-or-workspace-up";
              focusTitle = "Focus up";
              move = "move-window-up-or-to-workspace-up";
              moveTitle = "Move window up";
            };
            down = {
              arrow = "Down";
              letter = "J";
              focus = "focus-window-or-workspace-down";
              focusTitle = "Focus down";
              move = "move-window-down-or-to-workspace-down";
              moveTitle = "Move window down";
            };
          }
      // lib.mergeAttrsList (
        map (index: {
          "Mod+${toString index}" = withTitle (if index == 1 then "Go to workspace 1–9" else null) {
            focus-workspace = index;
          };
          "Mod+Shift+${toString index}" =
            withTitle (if index == 1 then "Move window to workspace 1–9" else null)
              {
                move-window-to-workspace = index;
              };
        }) (lib.range 1 9)
      )
      // lib.listToAttrs (
        map (
          branch:
          lib.nameValuePair "Mod+${lib.toUpper branch.key}" (
            once "${branch.desc} menu" {
              spawn = [
                (lib.getExe whichKey)
                "-k"
                branch.key
              ];
            }
          )
        ) branches
      );
    };
  };

  programs.wlr-which-key = {
    enable = true;
    package = wlrWhichKeyPackage;
    settings = {
      font = "${appearance.fonts.monospace} 13";
      # Fallback palette (Rosé Pine Dawn) used until Noctalia writes live colors.
      background = "#faf4ede6";
      color = "#575279";
      border = "#907aa9";
      separator = " ➜ ";
      border_width = 2;
      corner_r = 10;
      padding = 16;
      # Above the longest page, so that every page is a single column.
      rows_per_column = 10;
      column_padding = 28;
      anchor = "bottom";
      margin_bottom = 24;
      # Leave compositor binds active so menu keys toggle/switch and Mod+arrows
      # move focus across windows while a sticky menu stays open, without
      # relaxing remote-desktop shortcut inhibition.
      inhibit_compositor_keyboard_shortcuts = false;
      auto_kbd_layout = true;
      menu = map renderEntry hub;
    };
  };

  programs.noctalia.settings.theme.templates.user = {
    nix_niri = {
      enabled = true;
      input_path = "${noctaliaTemplateDirectory}/niri/niri.kdl";
      output_path = "${config.xdg.configHome}/niri/noctalia.kdl";
      index = 500;
    };
    nix_wlr_which_key_colors = {
      enabled = true;
      input_path = whichKeyColorsTemplate;
      output_path = "${config.xdg.configHome}/wlr-which-key/noctalia-colors.yaml";
      index = 510;
    };
  };
}
