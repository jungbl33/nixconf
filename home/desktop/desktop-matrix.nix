{
  applyCommunityThemes,
}:
{
  config,
  lib,
  osConfig,
  pkgs,
  zenPackage,
  ...
}:
let
  cfg = config.nixconf.desktopMatrix;

  browserProgram =
    let
      mainProgram = zenPackage.meta.mainProgram or null;
    in
    if builtins.isString mainProgram && mainProgram != "" then
      mainProgram
    else
      throw "The trusted Zen package must declare meta.mainProgram.";

  brightnessctl = lib.getExe pkgs.brightnessctl;
  browser = lib.getExe' zenPackage browserProgram;
  dms = lib.getExe pkgs.dux-shell;
  ghostty = lib.getExe config.programs.ghostty.package;
  noctalia = lib.getExe config.programs.noctalia.package;
  niriusd = "${pkgs.nirius}/bin/niriusd";
  onePassword = lib.getExe osConfig.programs._1password-gui.package;
  playerctl = lib.getExe pkgs.playerctl;
  wpctl = lib.getExe' pkgs.wireplumber "wpctl";
  yazi = lib.getExe config.programs.yazi.package;

  startSelectedDesktopShell = pkgs.writeShellScript "start-selected-desktop-shell" ''
    set -eu

    shell="''${NIXCONF_DESKTOP_SHELL:?matrix session did not select a desktop shell}"
    case "$shell" in
      noctalia)
        exec ${lib.escapeShellArg noctalia}
        ;;
      dms)
        export DMS_DISABLE_MATUGEN=1
        export TERMINAL=${lib.escapeShellArg ghostty}
        exec ${lib.escapeShellArg dms} run
        ;;
      *)
        echo "Unsupported NIXCONF_DESKTOP_SHELL: ''${NIXCONF_DESKTOP_SHELL}" >&2
        exit 64
        ;;
    esac
  '';

  maintainSelectedDesktopShell = pkgs.writeShellScript "maintain-selected-desktop-shell" ''
    set -eu

    shell="''${NIXCONF_DESKTOP_SHELL:?matrix session did not select a desktop shell}"
    case "$shell" in
      noctalia)
        exec ${lib.escapeShellArg (toString applyCommunityThemes)}
        ;;
      dms)
        exit 0
        ;;
      *)
        echo "Unsupported NIXCONF_DESKTOP_SHELL: ''${NIXCONF_DESKTOP_SHELL}" >&2
        exit 64
        ;;
    esac
  '';

  desktopShellAction = pkgs.writeShellScript "desktop-shell-action" ''
    set -eu

    shell="''${NIXCONF_DESKTOP_SHELL:?matrix session did not select a desktop shell}"
    action="''${1:-}"

    case "$shell:$action" in
      noctalia:launcher)
        exec ${lib.escapeShellArg noctalia} msg panel-toggle launcher
        ;;
      noctalia:control-center)
        exec ${lib.escapeShellArg noctalia} msg panel-toggle control-center
        ;;
      noctalia:settings)
        exec ${lib.escapeShellArg noctalia} msg settings-toggle
        ;;
      noctalia:lock)
        exec ${lib.escapeShellArg noctalia} msg session lock
        ;;
      noctalia:session-power)
        exec ${lib.escapeShellArg noctalia} msg session lock-and-suspend
        ;;
      noctalia:overview)
        exec ${lib.escapeShellArg noctalia} msg window-switcher
        ;;
      dms:launcher)
        exec ${lib.escapeShellArg dms} ipc call spotlight toggle
        ;;
      dms:control-center)
        exec ${lib.escapeShellArg dms} ipc call control-center toggle
        ;;
      dms:settings)
        exec ${lib.escapeShellArg dms} ipc call settings focusOrToggle
        ;;
      dms:lock)
        exec ${lib.escapeShellArg dms} ipc call lock lock
        ;;
      dms:session-power)
        # DMS 1.5.3 does not guarantee that its asynchronous lock is secure
        # before a following logind suspend. Its own power menu owns that
        # interaction without introducing a polling protocol here.
        exec ${lib.escapeShellArg dms} ipc call powermenu toggle
        ;;
      dms:overview)
        exec ${lib.escapeShellArg dms} ipc call hypr toggleOverview
        ;;
      *)
        echo "Unsupported desktop shell action: $shell:$action" >&2
        exit 64
        ;;
    esac
  '';

  shellAction =
    action:
    lib.escapeShellArgs [
      (toString desktopShellAction)
      action
    ];
  toLua = lib.generators.toLua { };

  hyprlandExtraConfig = ''
    local mainMod = "SUPER"

    local function scrolling_context()
      local window = hl.get_active_window()
      if not window or window.floating then
        return nil
      end

      local layout = window.layout
      if not layout or layout.name ~= "scrolling" or not layout.column then
        return nil
      end

      return {
        window = window,
        column = layout.column,
        row = layout.index_in_column,
      }
    end

    local function at_column_edge(context, direction)
      if direction == "u" then
        return context.row == 0
      end

      return context.row == (#context.column.windows - 1)
    end

    local function focus_window_or_workspace(direction, workspace)
      return function()
        local context = scrolling_context()
        if not context then
          hl.dispatch(hl.dsp.focus({ direction = direction }))
        elseif at_column_edge(context, direction) then
          hl.dispatch(hl.dsp.focus({ workspace = workspace }))
        else
          hl.dispatch(hl.dsp.layout("focus " .. direction))
        end
      end
    end

    local function move_window_or_workspace(direction, workspace)
      return function()
        local context = scrolling_context()
        if not context then
          hl.dispatch(hl.dsp.window.move({ direction = direction }))
        elseif at_column_edge(context, direction) then
          hl.dispatch(hl.dsp.window.move({
            window = context.window,
            workspace = workspace,
            follow = true,
          }))
        else
          hl.dispatch(hl.dsp.window.move({
            window = context.window,
            direction = direction,
          }))
        end
      end
    end

    local function switch_floating_tiling_focus()
      local window = hl.get_active_window()
      if window then
        if window.floating then
          hl.dispatch(hl.dsp.window.cycle_next({ tiled = true }))
        else
          hl.dispatch(hl.dsp.window.cycle_next({ floating = true }))
        end
      end
    end

    hl.on("hyprland.start", function()
      hl.exec_cmd(${toLua (toString startSelectedDesktopShell)})
      hl.exec_cmd(${toLua (toString maintainSelectedDesktopShell)})
      hl.exec_cmd(${
        toLua (
          lib.escapeShellArgs [
            onePassword
            "--silent"
          ]
        )
      })
    end)

    hl.bind(mainMod .. " + RETURN", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          ghostty
          "+new-window"
        ]
      )
    }))
    hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          ghostty
          "-e"
          yazi
        ]
      )
    }))
    hl.bind(mainMod .. " + B", hl.dsp.exec_cmd(${toLua browser}))

    hl.bind(mainMod .. " + Space", hl.dsp.exec_cmd(${toLua (shellAction "launcher")}))
    hl.bind(mainMod .. " + S", hl.dsp.exec_cmd(${toLua (shellAction "control-center")}))
    hl.bind(mainMod .. " + comma", hl.dsp.exec_cmd(${toLua (shellAction "settings")}))
    hl.bind(mainMod .. " + Escape", hl.dsp.exec_cmd(${toLua (shellAction "lock")}))
    hl.bind(mainMod .. " + SHIFT + Escape", hl.dsp.exec_cmd(${toLua (shellAction "session-power")}))
    hl.bind(mainMod .. " + TAB", hl.dsp.exec_cmd(${toLua (shellAction "overview")}))

    hl.bind(mainMod .. " + Q", hl.dsp.window.close())
    hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }))
    hl.bind(mainMod .. " + SHIFT + F", hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle" }))
    hl.bind(mainMod .. " + G", switch_floating_tiling_focus)
    hl.bind(mainMod .. " + SHIFT + G", hl.dsp.window.float({ action = "toggle" }))
    hl.bind(mainMod .. " + C", hl.dsp.layout("center"))
    hl.bind(mainMod .. " + R", hl.dsp.layout("colresize +conf"))

    hl.bind(mainMod .. " + H", hl.dsp.layout("focus l"))
    hl.bind(mainMod .. " + L", hl.dsp.layout("focus r"))
    hl.bind(mainMod .. " + K", focus_window_or_workspace("u", "r-1"))
    hl.bind(mainMod .. " + J", focus_window_or_workspace("d", "r+1"))

    hl.bind(mainMod .. " + SHIFT + H", hl.dsp.layout("consume_or_expel prev"))
    hl.bind(mainMod .. " + SHIFT + L", hl.dsp.layout("consume_or_expel next"))
    hl.bind(mainMod .. " + SHIFT + K", move_window_or_workspace("u", "r-1"))
    hl.bind(mainMod .. " + SHIFT + J", move_window_or_workspace("d", "r+1"))

    hl.bind(mainMod .. " + CTRL + H", hl.dsp.layout("swapcol l"))
    hl.bind(mainMod .. " + CTRL + L", hl.dsp.layout("swapcol r"))

    hl.bind(mainMod .. " + M", hl.dsp.focus({ monitor = "+1" }))
    hl.bind(mainMod .. " + SHIFT + M", hl.dsp.window.move({ monitor = "+1", follow = true }))

    hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true, description = "Move window" })
    hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true, description = "Resize window" })

    hl.gesture({ fingers = 3, direction = "horizontal", action = "scroll_move" })
    hl.gesture({ fingers = 3, direction = "vertical", action = "workspace" })

    for workspace = 1, 10 do
      local key = workspace % 10
      hl.bind(mainMod .. " + " .. key, hl.dsp.focus({ workspace = workspace }))
      hl.bind(mainMod .. " + SHIFT + " .. key, hl.dsp.window.move({ workspace = workspace, follow = false }))
    end

    hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          wpctl
          "set-volume"
          "@DEFAULT_AUDIO_SINK@"
          "5%+"
          "--limit"
          "1.0"
        ]
      )
    }), { locked = true, repeating = true })
    hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          wpctl
          "set-volume"
          "@DEFAULT_AUDIO_SINK@"
          "5%-"
        ]
      )
    }), { locked = true, repeating = true })
    hl.bind("XF86AudioMute", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          wpctl
          "set-mute"
          "@DEFAULT_AUDIO_SINK@"
          "toggle"
        ]
      )
    }), { locked = true })
    hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          wpctl
          "set-mute"
          "@DEFAULT_AUDIO_SOURCE@"
          "toggle"
        ]
      )
    }), { locked = true })
    hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          brightnessctl
          "set"
          "5%+"
        ]
      )
    }), { locked = true, repeating = true })
    hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          brightnessctl
          "set"
          "5%-"
        ]
      )
    }), { locked = true, repeating = true })
    hl.bind("XF86AudioPlay", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          playerctl
          "play-pause"
        ]
      )
    }), { locked = true })
    hl.bind("XF86AudioNext", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          playerctl
          "next"
        ]
      )
    }), { locked = true })
    hl.bind("XF86AudioPrev", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          playerctl
          "previous"
        ]
      )
    }), { locked = true })

    hl.bind("Print", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          dms
          "screenshot"
        ]
      )
    }))
    hl.bind("CTRL + Print", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          dms
          "screenshot"
          "full"
        ]
      )
    }))
    hl.bind("ALT + Print", hl.dsp.exec_cmd(${
      toLua (
        lib.escapeShellArgs [
          dms
          "screenshot"
          "window"
        ]
      )
    }))

    hl.window_rule({
      match = { class = "dev.noctalia.Noctalia" },
      float = true,
      size = { 1080, 920 },
    })

    hl.layer_rule({
      name = "noctalia",
      match = { namespace = "^noctalia-(bar-.+|notification|dock|panel|attached-panel|osd|window-switcher)$" },
      no_anim = true,
      ignore_alpha = 0.5,
      blur = true,
      blur_popups = true,
    })

    hl.layer_rule({
      name = "dms-base",
      match = { namespace = "^(quickshell)$" },
      no_anim = true,
    })

    hl.layer_rule({
      name = "dms",
      match = { namespace = "^dms:.*" },
      no_anim = true,
    })
  '';
in
{
  options.nixconf.desktopMatrix.enable = lib.mkEnableOption ''
    the Torvalds-only experimental Niri/Hyprland and Noctalia/DMS session matrix
  '';

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !(config.programs.noctalia.systemd.enable or false);
        message = "The desktop matrix requires compositor-owned Noctalia startup.";
      }
    ];

    wayland.windowManager = {
      niri.settings = {
        spawn-at-startup = lib.mkForce [
          [
            onePassword
            "--silent"
          ]
          [ (toString startSelectedDesktopShell) ]
          [ (toString maintainSelectedDesktopShell) ]
          [ niriusd ]
        ];

        binds = {
          "Mod+B".spawn = lib.mkForce [ browser ];
          "Mod+Space".spawn = lib.mkForce [
            (toString desktopShellAction)
            "launcher"
          ];
          "Mod+S".spawn = lib.mkForce [
            (toString desktopShellAction)
            "control-center"
          ];
          "Mod+Comma".spawn = lib.mkForce [
            (toString desktopShellAction)
            "settings"
          ];
          "Mod+Escape".spawn = lib.mkForce [
            (toString desktopShellAction)
            "lock"
          ];
          "Mod+Shift+Escape".spawn = lib.mkForce [
            (toString desktopShellAction)
            "session-power"
          ];
        };

        layer-rule = lib.mkAfter [
          {
            match._props.namespace = "^quickshell$";
            place-within-backdrop = true;
          }
          {
            match._props.namespace = "^dms:blurwallpaper$";
            place-within-backdrop = true;
          }
        ];
      };

      hyprland = {
        enable = true;
        package = null;
        portalPackage = null;
        configType = "lua";

        systemd = {
          enable = true;
          enableXdgAutostart = true;
        };

        settings = {
          monitor = [
            {
              output = "eDP-1";
              mode = "preferred";
              position = "auto";
              scale = 1;
            }
            {
              output = "";
              mode = "preferred";
              position = "auto";
              scale = "auto";
            }
          ];

          env = map (arguments: { _args = arguments; }) [
            [
              "NIXOS_OZONE_WL"
              "1"
            ]
            [
              "QT_QPA_PLATFORM"
              "wayland"
            ]
            [
              "QT_QPA_PLATFORMTHEME"
              "qt5ct"
            ]
            [
              "QT_STYLE_OVERRIDE"
              "Fusion"
            ]
            [
              "QT_IM_MODULE"
              ""
            ]
            [
              "QT_IM_MODULES"
              "wayland;fcitx"
            ]
            [
              "XMODIFIERS"
              "@im=fcitx"
            ]
            [
              "ELECTRON_OZONE_PLATFORM_HINT"
              "auto"
            ]
            [
              "XCURSOR_THEME"
              config.home.pointerCursor.name
            ]
            [
              "XCURSOR_SIZE"
              (toString config.home.pointerCursor.size)
            ]
            [
              "SSH_AUTH_SOCK"
              "${config.home.homeDirectory}/.1password/agent.sock"
            ]
            [
              "OP_BIOMETRIC_UNLOCK_ENABLED"
              "true"
            ]
            [
              "STARSHIP_CONFIG"
              config.programs.starship.configPath
            ]
          ];

          config = {
            input = {
              kb_layout = "kr";
              kb_variant = "kr104";
              follow_mouse = 0;
              touchpad = {
                tap_to_click = true;
                natural_scroll = true;
              };
            };

            general = {
              gaps_in = 5;
              gaps_out = 20;
              border_size = 3;
              layout = "scrolling";
              no_focus_fallback = true;
            };

            scrolling = {
              fullscreen_on_one_column = false;
              column_width = 0.75;
              focus_fit_method = 0;
              follow_focus = true;
              follow_min_visible = 0.4;
              explicit_column_widths = "0.5, 0.75";
              wrap_focus = false;
              wrap_swapcol = false;
              direction = "right";
            };

            gestures = {
              workspace_swipe_use_r = true;
              scrolling = {
                move_snap_to_grid = true;
                move_snap_cursor = true;
              };
            };

            decoration = {
              rounding = 20;
              rounding_power = 2;
              active_opacity = 1.0;
              inactive_opacity = 0.9;
              shadow.enabled = true;
            };

            misc = {
              disable_hyprland_logo = true;
              disable_splash_rendering = true;
            };
          };
        };

        extraConfig = hyprlandExtraConfig;
      };
    };
  };
}
