{
  communityThemeIds,
  zenPackage,
}:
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
  communityTemplateDirectory = "${noctaliaStateDirectory}/community-templates";
  themeApplyReceipt = "${noctaliaStateDirectory}/theme-apply-receipt.json";
  themeBootstrapStatus = "${noctaliaStateDirectory}/theme-bootstrap-status.json";
  communityCacheReadySource = builtins.readFile ./theme/community-cache-ready.py;
  communityCacheInspectorSha256 = builtins.hashString "sha256" communityCacheReadySource;
  communityCacheReady = pkgs.writeText "community-cache-ready.py" communityCacheReadySource;

  # Community downloads are asynchronous in Noctalia 5.0. Its ready callback
  # can be deduplicated against the pre-download render, so wait until every
  # catalog file has matching cache metadata and bytes. Request an idempotent
  # apply whenever another selected ID or catalog content generation becomes
  # ready, so one bad download does not prevent already-ready templates from
  # being projected and a same-ID catalog update is not mistaken for old work.
  # This worker is independent from shell startup: its failure cannot prevent
  # Noctalia from running.
  applyCommunityThemes = pkgs.writeShellScript "apply-noctalia-community-themes" ''
    set -eu

    receipt=${lib.escapeShellArg themeApplyReceipt}
    bootstrap_status=${lib.escapeShellArg themeBootstrapStatus}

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
      fastfetch_dir="$(${lib.getExe' pkgs.coreutils "dirname"} "$fastfetch_config")"
      ${lib.getExe' pkgs.coreutils "mkdir"} -p -- "$fastfetch_dir"
      umask 077
      fastfetch_staged="$(${lib.getExe' pkgs.coreutils "mktemp"} "$fastfetch_dir/.nixconf-fastfetch.XXXXXX")"
      ${lib.getExe' pkgs.coreutils "printf"} '{}\n' > "$fastfetch_staged"
      if ! ${lib.getExe' pkgs.coreutils "ln"} -- "$fastfetch_staged" "$fastfetch_config" 2>/dev/null; then
        echo "Fastfetch config appeared during initialization; preserving the existing path" >&2
      fi
      ${lib.getExe' pkgs.coreutils "rm"} -f -- "$fastfetch_staged"
    fi

    receipt_identity() {
      if [ -L "$receipt" ] || [ ! -f "$receipt" ]; then
        return 1
      fi
      if ! ${lib.getExe pkgs.jq} -e \
        --arg inspector_sha256 ${lib.escapeShellArg communityCacheInspectorSha256} '
        (.schema == 1)
        and ((.mode == "dark") or (.mode == "light"))
        and (.palette | type == "object")
        and ([
          .palette.primary,
          .palette.on_primary,
          .palette.background,
          .palette.on_background,
          .palette.surface,
          .palette.on_surface,
          .palette.error
        ] | all(.[]; (type == "string" and test("^#[0-9A-Fa-f]{6}$"))))
        and (.frontier | type == "array")
        and (.frontier == (.frontier | sort | unique))
        and (all(.frontier[]; type == "string" and test("^[A-Za-z0-9_.-]+:[0-9a-f]{64}$")))
        and (.inspector_sha256 == $inspector_sha256)
      ' "$receipt" >/dev/null 2>&1; then
        return 1
      fi
      ${lib.getExe' pkgs.coreutils "stat"} -c '%d:%i:%Y:%s' -- "$receipt"
    }

    receipt_frontier() {
      receipt_identity >/dev/null
      ${lib.getExe pkgs.jq} -r '.frontier[]' "$receipt"
    }

    publish_bootstrap_status() {
      frontier_json="$(${lib.getExe' pkgs.coreutils "printf"} '%s' "$current_frontier" \
        | ${lib.getExe pkgs.jq} -Rsc 'split("\n") | map(select(length > 0)) | sort')"
      receipt_sha256="$(${lib.getExe' pkgs.coreutils "sha256sum"} "$receipt" | ${lib.getExe' pkgs.coreutils "cut"} -d ' ' -f 1)"
      status_staged="$(${lib.getExe' pkgs.coreutils "mktemp"} "$bootstrap_status.nixconf-publish.XXXXXX")"
      ${lib.getExe pkgs.jq} -n \
        --argjson frontier "$frontier_json" \
        --arg inspector_sha256 ${lib.escapeShellArg communityCacheInspectorSha256} \
        --arg receipt_sha256 "$receipt_sha256" \
        '{
          schema: 1,
          frontier: $frontier,
          inspector_sha256: $inspector_sha256,
          receipt_sha256: $receipt_sha256
        }' > "$status_staged"
      ${lib.getExe' pkgs.coreutils "mv"} -f -T -- "$status_staged" "$bootstrap_status"
    }

    completed_frontier=
    missing_once_frontier=
    frontier_was_completed() {
      for completed_entry in $completed_frontier; do
        if [ "$completed_entry" = "$1" ]; then
          return 0
        fi
      done
      return 1
    }
    remember_completed_frontier() {
      if ! frontier_was_completed "$1"; then
        if [ -z "$completed_frontier" ]; then
          completed_frontier=$1
        else
          completed_frontier="$completed_frontier $1"
        fi
      fi
    }

    selected_count=${toString (builtins.length communityThemeIds)}
    request_pending=0
    pending_receipt_identity=
    pending_current_frontier=
    status_published_frontier=
    current_count=0
    attempts=0
    while [ "$attempts" -lt 90 ]; do
      if [ "$request_pending" -eq 1 ]; then
        published_identity="$(receipt_identity || true)"
        if [ -n "$published_identity" ] \
          && [ "$published_identity" != "$pending_receipt_identity" ]; then
          # Complete only generations that were current both when the request
          # was sent and when the terminal receipt sampled cache state. A new
          # generation that appears while the worker runs must cause another
          # request instead of hitchhiking on this receipt.
          published_frontier="$(receipt_frontier || true)"
          for pending_entry in $pending_current_frontier; do
            for published_entry in $published_frontier; do
              if [ "$pending_entry" = "$published_entry" ]; then
                remember_completed_frontier "$pending_entry"
                break
              fi
            done
          done
          request_pending=0
          pending_receipt_identity=
          pending_current_frontier=
        fi
      fi

      current_frontier="$(${lib.getExe pkgs.python3} ${lib.escapeShellArg communityCacheReady} \
        --frontier \
        ${lib.escapeShellArg communityTemplateDirectory} \
        ${lib.escapeShellArgs communityThemeIds} 2>/dev/null || true)"
      current_count="$(${lib.getExe' pkgs.coreutils "printf"} '%s\n' "$current_frontier" \
        | ${lib.getExe' pkgs.gnugrep "grep"} -cve '^$' || true)"

      # A cache generation that leaves current and later re-enters must be
      # applied again. Require two consecutive misses before forgetting it:
      # upstream rewrites cache metadata non-atomically, and one transient read
      # must not churn every global hook. Unchanged current generations remain
      # completed.
      pruned_completed_frontier=
      next_missing_once_frontier=
      for completed_entry in $completed_frontier; do
        still_current=0
        for frontier_entry in $current_frontier; do
          if [ "$frontier_entry" = "$completed_entry" ]; then
            still_current=1
            break
          fi
        done
        was_missing_once=0
        for missing_entry in $missing_once_frontier; do
          if [ "$missing_entry" = "$completed_entry" ]; then
            was_missing_once=1
            break
          fi
        done

        if [ "$still_current" -eq 1 ] || [ "$was_missing_once" -eq 0 ]; then
          if [ -z "$pruned_completed_frontier" ]; then
            pruned_completed_frontier=$completed_entry
          else
            pruned_completed_frontier="$pruned_completed_frontier $completed_entry"
          fi
        fi
        if [ "$still_current" -eq 0 ] && [ "$was_missing_once" -eq 0 ]; then
          if [ -z "$next_missing_once_frontier" ]; then
            next_missing_once_frontier=$completed_entry
          else
            next_missing_once_frontier="$next_missing_once_frontier $completed_entry"
          fi
        fi
      done
      completed_frontier="$pruned_completed_frontier"
      missing_once_frontier="$next_missing_once_frontier"

      has_new_current_frontier=0
      for frontier_entry in $current_frontier; do
        if ! frontier_was_completed "$frontier_entry"; then
          has_new_current_frontier=1
          break
        fi
      done

      if [ "$request_pending" -eq 0 ] && [ "$has_new_current_frontier" -eq 1 ]; then
        before_identity="$(receipt_identity || true)"
        # IPC success means only that Noctalia accepted the apply request; hook
        # completion and live consumer refresh remain runtime observations. A
        # later receipt proves that a worker reached the final user template,
        # but concurrent palette requests prevent exact request correlation.
        if ${lib.escapeShellArg noctalia} msg templates-apply >/dev/null 2>&1; then
          request_pending=1
          pending_receipt_identity="$before_identity"
          pending_current_frontier="$current_frontier"
        fi
      fi

      all_current_frontier_completed=1
      for frontier_entry in $current_frontier; do
        if ! frontier_was_completed "$frontier_entry"; then
          all_current_frontier_completed=0
          break
        fi
      done
      if [ "$current_count" -eq "$selected_count" ] \
        && [ "$request_pending" -eq 0 ] \
        && [ "$all_current_frontier_completed" -eq 1 ]; then
        if [ "$status_published_frontier" != "$current_frontier" ]; then
          publish_bootstrap_status
          status_published_frontier="$current_frontier"
        fi
      fi

      attempts=$((attempts + 1))
      ${lib.getExe' pkgs.coreutils "sleep"} 1
    done

    if [ "$current_count" -ne "$selected_count" ] \
      || [ "$request_pending" -ne 0 ] \
      || [ "$all_current_frontier_completed" -ne 1 ]; then
      unready_count=$((selected_count - current_count))
      echo "Noctalia community template observation window ended: ready=$current_count unready=$unready_count" >&2
    fi
    exit 0
  '';
in
{
  imports = [
    (import ./desktop-matrix.nix {
      inherit applyCommunityThemes zenPackage;
    })
  ];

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
        [ noctalia ]
        [ (toString applyCommunityThemes) ]
        [ niriusd ]
      ];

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
          # PiP remains readable while another window has focus. Keep this after
          # the appearance rules so they cannot fade the video.
          match._props = {
            app-id = "(firefox|zen)$";
            title = "^Picture-in-Picture$";
          };
          open-floating = true;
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
        "Mod+E".spawn = [
          ghostty
          "-e"
          yazi
        ];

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
          hotkey-overlay-title = "Lock and suspend (DMS: power menu)";
        };
        "Mod+Shift+Escape".spawn = [
          noctalia
          "msg"
          "session"
          "lock-and-suspend"
        ];
        "Mod+Tab" = {
          _props.repeat = false;
          toggle-overview = [ ];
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
        "Mod+G" = {
          _props.repeat = false;
          switch-focus-between-floating-and-tiling = [ ];
        };
        "Mod+Shift+G" = {
          _props.repeat = false;
          toggle-window-floating = [ ];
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

        # H/L: horizontal neighbours; J/K: workspaces; U/I: column members.
        # Arrows always name the physical monitor direction.
        "Mod+H".focus-column-left = [ ];
        "Mod+L".focus-column-right = [ ];
        "Mod+J".focus-workspace-down = [ ];
        "Mod+K".focus-workspace-up = [ ];
        "Mod+U".focus-window-down = [ ];
        "Mod+I".focus-window-up = [ ];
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
        "Mod+Shift+H".swap-window-left = [ ];
        "Mod+Shift+L".swap-window-right = [ ];

        # Ctrl rearranges the native unit: a column horizontally, its member
        # vertically, or the active floating window's coordinates.
        "Mod+Ctrl+H".move-column-left = [ ];
        "Mod+Ctrl+L".move-column-right = [ ];
        "Mod+Ctrl+U".move-window-down = [ ];
        "Mod+Ctrl+I".move-window-up = [ ];
        "Mod+Ctrl+K".move-column-to-workspace-up = [ ];
        "Mod+Ctrl+J".move-column-to-workspace-down = [ ];
        "Mod+Ctrl+Left".move-column-to-monitor-left = [ ];
        "Mod+Ctrl+Right".move-column-to-monitor-right = [ ];
        "Mod+Ctrl+Up".move-column-to-monitor-up = [ ];
        "Mod+Ctrl+Down".move-column-to-monitor-down = [ ];

        # Shift transfers only the selected window; workspace transfers follow.
        "Mod+Shift+K".move-window-to-workspace-up = [ ];
        "Mod+Shift+J".move-window-to-workspace-down = [ ];
        "Mod+Shift+Left".move-window-to-monitor-left = [ ];
        "Mod+Shift+Right".move-window-to-monitor-right = [ ];
        "Mod+Shift+Up".move-window-to-monitor-up = [ ];
        "Mod+Shift+Down".move-window-to-monitor-down = [ ];

        # Ctrl+Shift moves the workspace itself.
        "Mod+Ctrl+Shift+K".move-workspace-up = [ ];
        "Mod+Ctrl+Shift+J".move-workspace-down = [ ];
        "Mod+Ctrl+Shift+Left".move-workspace-to-monitor-left = [ ];
        "Mod+Ctrl+Shift+Right".move-workspace-to-monitor-right = [ ];
        "Mod+Ctrl+Shift+Up".move-workspace-to-monitor-up = [ ];
        "Mod+Ctrl+Shift+Down".move-workspace-to-monitor-down = [ ];

        # Alt changes dimensions, not position. Use left Alt with kr104.
        "Mod+Alt+H".set-window-width = "-10%";
        "Mod+Alt+L".set-window-width = "+10%";
        "Mod+Alt+K".set-window-height = "-10%";
        "Mod+Alt+J".set-window-height = "+10%";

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

  xdg.configFile = {
    "systemd/user/${ghosttyService}.d/50-nixconf-session.conf".text = ''
      [Unit]
      After=graphical-session.target
      PartOf=graphical-session.target

      [Service]
      Environment="SSH_AUTH_SOCK=${config.home.homeDirectory}/.1password/agent.sock"
      Environment="OP_BIOMETRIC_UNLOCK_ENABLED=true"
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
        # Noctalia follows wallpaper and theme changes, tinting with the
        # current palette's Surface color rather than a fixed light/dark color.
        backdrop = {
          enabled = true;
        };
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

    # Ghostty starts Nushell directly so its native SSH integration is injected.
    # Nushell must load the Home environment without the Bash login trampoline.
    nushell.loadSessionVariables = true;
    ghostty = {
      enable = true;
      systemd.enable = true;

      settings = {
        command = lib.getExe pkgs.nushell;
        shell-integration-features = "ssh-env,ssh-terminfo";

        # Helix and other TUIs paint explicit cell backgrounds too.
        background-opacity-cells = true;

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
