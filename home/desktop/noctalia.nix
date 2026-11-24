{
  config,
  lib,
  pkgs,
  ...
}:
let
  communityThemeIds = import ./theme/community-inventory.nix;
  noctalia = lib.getExe config.programs.noctalia.package;
  niriusd = "${pkgs.nirius}/bin/niriusd";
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
    ./theme
    (import ./desktop-matrix.nix { inherit applyCommunityThemes; })
  ];

  programs.noctalia = {
    enable = true;
    package = pkgs.noctalia;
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

  # Keep startup ordering of the shell, its independent maintenance worker,
  # and the compositor helper identical to the existing session.
  wayland.windowManager.niri.settings = {
    spawn-at-startup = [
      [ noctalia ]
      [ (toString applyCommunityThemes) ]
      [ niriusd ]
    ];
  };

  # App-managed settings.toml remains a later, mutable per-host layer.
  xdg.configFile."noctalia/10-shared-ui.toml".source = ./noctalia/10-shared-ui.toml;
}
