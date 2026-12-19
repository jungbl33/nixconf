{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
}:
let
  workstations = {
    inherit
      neumann
      torvalds
      turing
      ;
  };

  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  torvaldsNiriFloatCtlPkgs = builtins.filter (
    pkg: (lib.getName pkg) == "niri-float-ctl"
  ) torvaldsHome.home.packages;
  torvaldsNiriusPkgs = builtins.filter (
    pkg: (pkg.pname or null) == "nirius"
  ) torvaldsHome.home.packages;
  torvaldsNiriFloatCtl = builtins.head torvaldsNiriFloatCtlPkgs;
  torvaldsNirius = builtins.head torvaldsNiriusPkgs;
  torvaldsWlrWhichKey = lib.getExe torvaldsHome.programs.wlr-which-key.package;
  torvaldsWpctl = lib.getExe' torvalds.config.services.pipewire.wireplumber.package "wpctl";
  torvaldsPushToTalkSpawn =
    (torvaldsHome.wayland.windowManager.niri.settings.binds."Mod+V".press or { }).spawn or [ ];
  torvaldsPushToTalk =
    if builtins.length torvaldsPushToTalkSpawn == 2 then builtins.head torvaldsPushToTalkSpawn else "";

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        sysCfg = host.config;
        home = sysCfg.home-manager.users.jungblee;
        sysNiri = sysCfg.programs.niri.package;
        hmNiri = home.wayland.windowManager.niri.package;
        portal = sysCfg.xdg.portal.config.niri or { };
        niriFloatCtlPkgs = builtins.filter (pkg: (lib.getName pkg) == "niri-float-ctl") home.home.packages;
        niriusPkgs = builtins.filter (pkg: (pkg.pname or null) == "nirius") home.home.packages;
        startup = home.wayland.windowManager.niri.settings.spawn-at-startup or [ ];
        niriusdExe = if niriusPkgs == [ ] then "" else lib.getExe' (builtins.head niriusPkgs) "niriusd";
        niriusdStartupEntries = builtins.filter (
          entry: entry != [ ] && lib.hasSuffix "/niriusd" (builtins.head entry)
        ) startup;
        pttPressSpawn = (home.wayland.windowManager.niri.settings.binds."Mod+V".press or { }).spawn or [ ];
      in
      lib.optional (!(sysCfg.programs.niri.enable or false)) "${name}-niri-disabled"
      ++ lib.optional (sysNiri.outPath != hmNiri.outPath) "${name}-niri-package-mismatch"
      ++ lib.optional (
        (portal."org.freedesktop.impl.portal.GlobalShortcuts" or null) != "gnome"
      ) "${name}-global-shortcuts-portal-missing"
      ++ lib.optional (builtins.length niriFloatCtlPkgs != 1) "${name}-niri-float-ctl-count-invalid"
      ++ lib.optional (builtins.length niriusPkgs != 1) "${name}-nirius-count-invalid"
      ++ lib.optional (
        builtins.length niriFloatCtlPkgs == 1
        && builtins.length torvaldsNiriFloatCtlPkgs == 1
        && (builtins.head niriFloatCtlPkgs).outPath != torvaldsNiriFloatCtl.outPath
      ) "${name}-niri-float-ctl-package-mismatch"
      ++ lib.optional (
        builtins.length niriusPkgs == 1
        && builtins.length torvaldsNiriusPkgs == 1
        && (builtins.head niriusPkgs).outPath != torvaldsNirius.outPath
      ) "${name}-nirius-package-mismatch"
      ++ lib.optional (niriusdStartupEntries != [ [ niriusdExe ] ]) "${name}-niriusd-startup-invalid"
      ++ lib.optional (!(home.programs.wlr-which-key.enable or false)) "${name}-wlr-which-key-disabled"
      ++ lib.optional (
        torvaldsPushToTalk == ""
        ||
          pttPressSpawn != [
            torvaldsPushToTalk
            "press"
          ]
      ) "${name}-push-to-talk-package-mismatch"
    ) workstations
  );

  validatedNiriConfigs = lib.mapAttrsToList (
    name: host:
    "${name}=${host.config.home-manager.users.jungblee.xdg.configFile."niri/config.kdl".source}=${
      host.config.home-manager.users.jungblee.xdg.configFile."wlr-which-key/config.yaml".source
    }"
  ) workstations;
in
{
  niri-contract =
    if workstationFailures != [ ] then
      throw "Niri contract failed: ${lib.concatStringsSep ", " workstationFailures}"
    else
      pkgs.runCommand "niri-contract"
        {
          nativeBuildInputs = [
            pkgs.gnugrep
            (pkgs.python3.withPackages (
              ps: with ps; [
                kdl-py
                pyyaml
              ]
            ))
            torvaldsNirius
          ];
        }
        ''
          python3 - \
            ${lib.escapeShellArg (lib.getExe torvaldsNiriFloatCtl)} \
            ${lib.escapeShellArg torvaldsPushToTalk} \
            ${lib.escapeShellArg torvaldsWlrWhichKey} \
            ${lib.escapeShellArgs validatedNiriConfigs} <<'PY'
          import sys
          from pathlib import Path

          import kdl
          import yaml

          expected_float_ctl, expected_ptt, expected_which_key = sys.argv[1:4]

          def child(parent, name):
              nodes = [node for node in parent.nodes if node.name == name]
              assert len(nodes) == 1, (host, name, nodes)
              return nodes[0]

          def check_spawn(binding, expected_executable, *arguments):
              argv = child(binding, "spawn").args
              assert argv == [expected_executable, *arguments], (
                  host, binding.name, argv, expected_executable, arguments
              )

          for arg in sys.argv[4:]:
              host, path, wk_path = arg.split("=", 2)
              binds = child(kdl.parse(Path(path).read_text(encoding="utf-8")), "binds")
              bind_names = {node.name for node in binds.nodes}
              mod = child(binds, "Mod")
              assert [node.name for node in mod.nodes] == ["release"], (host, mod)
              child(child(mod, "release"), "toggle-overview")

              mic = child(binds, "Mod+V")
              assert mic.props.get("allow-when-locked") is True, (host, mic.props)
              for phase in ("press", "release"):
                  check_spawn(child(mic, phase), expected_ptt, phase)

              check_spawn(child(binds, "Mod+Ctrl+I"), expected_float_ctl, "float")
              check_spawn(child(binds, "Mod+W"), expected_which_key)
              for retired in ("Mod+Shift+I", "Mod+Alt+I", "Mod+Alt+Shift+I"):
                  assert retired not in bind_names, (host, retired, "should live under Mod+W leader menu")

              wk_cfg = yaml.safe_load(Path(wk_path).read_text(encoding="utf-8"))
              assert wk_cfg.get("inhibit_compositor_keyboard_shortcuts") is True, (host, wk_cfg)
              menu = {entry["key"]: entry for entry in wk_cfg["menu"]}
              for key, action in (
                  ("f", "float"),
                  ("h", "float-hide"),
                  ("s", "scratchpad-toggle"),
                  ("a", "scratchpad-hide"),
                  ("p", "pip-hide"),
              ):
                  assert menu[key]["cmd"] == f"{expected_float_ctl} {action}", (host, key, menu.get(key))
              assert "submenu" in menu["w"] and "submenu" in menu["x"], (host, menu)
          PY

          # Exercise push-to-talk across >128 KiB inspect output (exceeding Linux's 64 KiB pipe buffer),
          # default-source switch, repeat release after cleanup, vanished source, and stale recorded source on inspect failure.
          cat > "$TMPDIR/wpctl-stub" <<'EOF'
          #!${pkgs.runtimeShell}
          if [ "$1" = "inspect" ] && [ "$2" = "@DEFAULT_AUDIO_SOURCE@" ]; then
            if [ -n "''${PTT_INSPECT_FAIL:-}" ]; then
              exit 1
            fi
            {
              printf 'id %s, type PipeWire:Interface:Node\n' "$(cat "$PTT_DEFAULT_SOURCE")"
              # Emit ~160 KiB so piping to `head -n 1` deterministically fails with SIGPIPE under pipefail.
              i=0
              while [ "$i" -lt 2000 ]; do
                printf '    property.padding.%04d = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"\n' "$i"
                i=$((i + 1))
              done
            } || exit $?
            exit 0
          fi
          printf '%s\n' "$*" >> "$PTT_LOG"
          if [ -n "''${PTT_FAIL_TARGET:-}" ] && [ "$1" = "set-mute" ] && [ "$2" = "$PTT_FAIL_TARGET" ]; then
            exit 1
          fi
          EOF
          chmod +x "$TMPDIR/wpctl-stub"
          substitute ${lib.escapeShellArg torvaldsPushToTalk} "$TMPDIR/niri-push-to-talk" \
            --replace-fail ${lib.escapeShellArg torvaldsWpctl} "$TMPDIR/wpctl-stub"
          chmod +x "$TMPDIR/niri-push-to-talk"

          export XDG_RUNTIME_DIR="$TMPDIR/runtime"
          mkdir -m 0700 "$XDG_RUNTIME_DIR"
          export PTT_DEFAULT_SOURCE="$TMPDIR/default-source"
          export PTT_LOG="$TMPDIR/wpctl.log"

          printf '42\n' > "$PTT_DEFAULT_SOURCE"
          "$TMPDIR/niri-push-to-talk" press
          printf '99\n' > "$PTT_DEFAULT_SOURCE"
          "$TMPDIR/niri-push-to-talk" release
          # A second release after cleanup must fall back to @DEFAULT_AUDIO_SOURCE@ instead of stale 42.
          "$TMPDIR/niri-push-to-talk" release
          printf 'set-mute 42 0\nset-mute 42 1\nset-mute @DEFAULT_AUDIO_SOURCE@ 1\n' > "$TMPDIR/expected-ptt.log"
          cmp "$TMPDIR/expected-ptt.log" "$PTT_LOG"

          # Failed mute on release must preserve recorded source ID for retry while muting current default.
          : > "$PTT_LOG"
          printf '42\n' > "$PTT_DEFAULT_SOURCE"
          "$TMPDIR/niri-push-to-talk" press
          printf '99\n' > "$PTT_DEFAULT_SOURCE"
          if PTT_FAIL_TARGET=42 "$TMPDIR/niri-push-to-talk" release; then
            echo "push-to-talk release succeeded despite failing to mute recorded source" >&2
            exit 1
          fi
          "$TMPDIR/niri-push-to-talk" release
          "$TMPDIR/niri-push-to-talk" release
          printf 'set-mute 42 0\nset-mute 42 1\nset-mute @DEFAULT_AUDIO_SOURCE@ 1\nset-mute 42 1\nset-mute @DEFAULT_AUDIO_SOURCE@ 1\n' > "$TMPDIR/expected-ptt-retry.log"
          cmp "$TMPDIR/expected-ptt-retry.log" "$PTT_LOG"

          # Press when inspect fails must fail closed (mute prior recorded source, never unmute default),
          # even if default changes before release.
          : > "$PTT_LOG"
          printf '42\n' > "$PTT_DEFAULT_SOURCE"
          "$TMPDIR/niri-push-to-talk" press
          if PTT_INSPECT_FAIL=1 "$TMPDIR/niri-push-to-talk" press 2>/dev/null; then
            echo "push-to-talk press succeeded when default audio source could not be resolved" >&2
            exit 1
          fi
          printf '99\n' > "$PTT_DEFAULT_SOURCE"
          "$TMPDIR/niri-push-to-talk" release
          printf 'set-mute 42 0\nset-mute 42 1\nset-mute @DEFAULT_AUDIO_SOURCE@ 1\n' > "$TMPDIR/expected-ptt-inspect-fail.log"
          cmp "$TMPDIR/expected-ptt-inspect-fail.log" "$PTT_LOG"

          nirius scratchpad-toggle --help | grep -Fq -- '--id'
          nirius scratchpad-remove --help | grep -Fq -- '--id'
          nirius scratchpad-hide-all --help >/dev/null
          nirius float-park --help | grep -Fq -- '--home-ws-id'
          nirius float-restore --help | grep -Fq -- '--ws-id'
          nirius list-parked-floats --help >/dev/null
          nirius follow-mode-set --help | grep -Fq -- '--id'
          nirius follow-mode-set --help | grep -Fq -- '--policy'

          help_out="$(${lib.escapeShellArg (lib.getExe torvaldsNiriFloatCtl)} --help)"
          for cmd in float float-hide pip-hide scratchpad-toggle scratchpad-hide; do
            printf '%s\n' "$help_out" | grep -Eq "(^|[^A-Za-z0-9_-])$cmd([^A-Za-z0-9_-]|$)"
          done

          touch "$out"
        '';
}
