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

  findPkgByName = target: packages: builtins.filter (pkg: (lib.getName pkg) == target) packages;
  findPkgByPname = target: packages: builtins.filter (pkg: (pkg.pname or null) == target) packages;

  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  torvaldsNiri = torvalds.config.programs.niri.package;
  torvaldsNiriFloatCtlPkgs = findPkgByName "niri-float-ctl" torvaldsHome.home.packages;
  torvaldsNiriusPkgs = findPkgByPname "nirius" torvaldsHome.home.packages;
  torvaldsWhichKeyWrapPkgs = findPkgByName "niri-which-key" torvaldsHome.home.packages;
  torvaldsCaptureWrapPkgs = findPkgByName "niri-which-key-capture" torvaldsHome.home.packages;
  torvaldsNiriFloatCtl = builtins.head torvaldsNiriFloatCtlPkgs;
  torvaldsNirius = builtins.head torvaldsNiriusPkgs;
  torvaldsWlrWhichKey = lib.getExe torvaldsHome.programs.wlr-which-key.package;
  torvaldsWhichKeyWrap = lib.getExe (builtins.head torvaldsWhichKeyWrapPkgs);
  torvaldsCaptureWrap = lib.getExe (builtins.head torvaldsCaptureWrapPkgs);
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
        niriFloatCtlPkgs = findPkgByName "niri-float-ctl" home.home.packages;
        niriusPkgs = findPkgByPname "nirius" home.home.packages;
        whichKeyWrapPkgs = findPkgByName "niri-which-key" home.home.packages;
        captureWrapPkgs = findPkgByName "niri-which-key-capture" home.home.packages;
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
      ++ lib.optional (builtins.length whichKeyWrapPkgs != 1) "${name}-niri-which-key-count-invalid"
      ++ lib.optional (
        builtins.length captureWrapPkgs != 1
      ) "${name}-niri-which-key-capture-count-invalid"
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
            ${lib.escapeShellArg (lib.getExe torvaldsNiri)} \
            ${lib.escapeShellArg (lib.getExe torvaldsNiriFloatCtl)} \
            ${lib.escapeShellArg torvaldsPushToTalk} \
            ${lib.escapeShellArg torvaldsWlrWhichKey} \
            ${lib.escapeShellArg torvaldsWhichKeyWrap} \
            ${lib.escapeShellArg torvaldsCaptureWrap} \
            ${lib.escapeShellArg (pkgs.makeFontsConf { fontDirectories = [ ]; })} \
            ${lib.escapeShellArgs validatedNiriConfigs} <<'PY'
          import os
          import subprocess
          import sys
          import tempfile
          from pathlib import Path

          import kdl
          import yaml

          (
              niri_bin,
              expected_float_ctl,
              expected_ptt,
              wlr_which_key_bin,
              expected_wk_wrap,
              expected_cap_wrap,
              fontconfig_file,
          ) = sys.argv[1:8]

          def child(parent, name):
              nodes = [node for node in parent.nodes if node.name == name]
              assert len(nodes) == 1, (host, name, nodes)
              return nodes[0]

          def check_spawn(binding, expected_executable, *arguments):
              argv = child(binding, "spawn").args
              assert argv == [expected_executable, *arguments], (
                  host, binding.name, argv, expected_executable, arguments
              )

          def find_entry(entries, key):
              matches = [e for e in entries if e.get("key") == key]
              assert len(matches) == 1, (host, key, matches)
              return matches[0]

          def verify_pages(entries, path=""):
              visible = [e for e in entries if not e.get("hidden", False)]
              non_footer = [
                  e for e in visible
                  if not (e.get("key") == "Escape" and e.get("desc") == "Done")
              ]
              assert 1 <= len(non_footer) <= 8, (host, path, len(non_footer), non_footer)
              paths = [path]
              for entry in entries:
                  if "submenu" in entry:
                      sub_path = f"{path} {entry['key']}".strip()
                      paths.extend(verify_pages(entry["submenu"], sub_path))
              return paths

          for arg in sys.argv[8:]:
              host, kdl_path, wk_path = arg.split("=", 2)

              # Validate rendered KDL with pinned niri binary.
              val = subprocess.run(
                  [niri_bin, "validate", "-c", kdl_path],
                  capture_output=True,
                  text=True,
              )
              assert val.returncode == 0, (host, val.stdout, val.stderr)

              doc = kdl.parse(Path(kdl_path).read_text(encoding="utf-8"))

              # Layout and animation invariants.
              layout = child(doc, "layout")
              for n in layout.nodes:
                  if n.name == "empty-workspace-above-first":
                      assert n.args == [False], (host, "empty-workspace-above-first must be false", n)
              anim = child(doc, "animations")
              wm_spring = child(child(anim, "window-movement"), "spring")
              assert wm_spring.props.get("stiffness") == 1000, (host, wm_spring.props)
              assert wm_spring.props.get("damping-ratio") == 1.0, (host, wm_spring.props)

              # Recent-windows MRU invariants: Alt+Tab + Mod+grave, never Alt+grave.
              recent_binds = child(child(doc, "recent-windows"), "binds")
              recent_names = {n.name for n in recent_binds.nodes}
              assert {"Alt+Tab", "Alt+Shift+Tab", "Mod+grave", "Mod+Shift+grave"} <= recent_names, (
                  host, recent_names
              )
              assert "Alt+grave" not in recent_names, (host, recent_names)

              binds = child(doc, "binds")
              bind_names = {node.name for node in binds.nodes}

              # No 3-modifier chords and no Mod+Alt chords anywhere.
              for bname in bind_names:
                  parts = bname.split("+")
                  mods = [p for p in parts[:-1] if p in {"Mod", "Ctrl", "Shift", "Alt", "Super"}]
                  assert len(mods) <= 2, (host, bname, "3+ modifier chord prohibited")
                  assert not ("Mod" in mods and "Alt" in mods), (host, bname, "Mod+Alt prohibited")

              mod = child(binds, "Mod")
              assert [node.name for node in mod.nodes] == ["release"], (host, mod)
              child(child(mod, "release"), "toggle-overview")

              mic = child(binds, "Mod+V")
              assert mic.props.get("allow-when-locked") is True, (host, mic.props)
              for phase in ("press", "release"):
                  check_spawn(child(mic, phase), expected_ptt, phase)

              ungrab = child(binds, "Mod+Ctrl+Escape")
              assert ungrab.props.get("allow-inhibiting") is False, (host, ungrab.props)
              child(ungrab, "toggle-keyboard-shortcuts-inhibit")

              child(child(binds, "Mod+Z"), "maximize-column")
              child(child(binds, "Mod+Tab"), "focus-workspace-previous")
              child(child(binds, "Mod+Page_Up"), "focus-workspace-up")
              child(child(binds, "Mod+Page_Down"), "focus-workspace-down")

              # Direct single-letter which-key hub and six branches.
              check_spawn(child(binds, "Mod+Slash"), expected_wk_wrap)
              for letter in ("m", "r", "f", "p", "c", "s"):
                  check_spawn(child(binds, f"Mod+{letter.upper()}"), expected_wk_wrap, "-k", letter)

              # Hardware keys remain direct, usable locked and uninhibitable.
              for hw in (
                  "XF86AudioRaiseVolume",
                  "XF86AudioLowerVolume",
                  "XF86AudioMute",
                  "XF86AudioMicMute",
                  "XF86MonBrightnessUp",
                  "XF86MonBrightnessDown",
                  "XF86AudioPlay",
                  "XF86AudioNext",
                  "XF86AudioPrev",
              ):
                  node = child(binds, hw)
                  assert node.props.get("allow-when-locked") is True, (host, hw, node.props)
                  assert node.props.get("allow-inhibiting") is False, (host, hw, node.props)

              # Turing-only software volume fallback.
              turing_vol = {"Mod+Equal", "Mod+Minus", "Mod+BackSpace"}
              if host == "turing":
                  assert turing_vol <= bind_names, (host, turing_vol - bind_names)
                  for key in turing_vol:
                      node = child(binds, key)
                      assert node.props.get("allow-when-locked") is True, (host, key, node.props)
                      assert node.props.get("allow-inhibiting") is False, (host, key, node.props)
              else:
                  assert not (turing_vol & bind_names), (host, turing_vol & bind_names)

              # Retired legacy bindings must stay absent.
              for retired in ("Mod+Ctrl+I", "Mod+Shift+I", "Mod+U", "Mod+Ctrl+U", "Mod+W", "Mod+E"):
                  assert retired not in bind_names, (host, retired)

              # Validate wlr-which-key YAML structure and row limits.
              wk_cfg = yaml.safe_load(Path(wk_path).read_text(encoding="utf-8"))
              assert wk_cfg.get("anchor") == "bottom", (host, wk_cfg.get("anchor"))
              assert wk_cfg.get("inhibit_compositor_keyboard_shortcuts") is True, (host, wk_cfg)
              assert wk_cfg.get("auto_kbd_layout") is True, (host, wk_cfg)

              all_paths = verify_pages(wk_cfg["menu"])
              assert len(all_paths) >= 13, (host, all_paths)

              # Key menu target checks.
              pip_menu = find_entry(wk_cfg["menu"], "p")["submenu"]
              assert find_entry(pip_menu, "r")["cmd"] == f"{expected_float_ctl} --active-window reset pip"
              assert find_entry(pip_menu, "h")["cmd"] == f"{expected_float_ctl} --active-window pip-hide"
              assert find_entry(pip_menu, "Tab")["cmd"] == f"{expected_float_ctl} --active-window pip-focus"

              float_menu = find_entry(wk_cfg["menu"], "f")["submenu"]
              assert find_entry(float_menu, "f")["cmd"] == f"{expected_float_ctl} --active-window toggle"
              assert find_entry(float_menu, "r")["cmd"] == f"{expected_float_ctl} --active-window reset"
              assert find_entry(float_menu, "d")["cmd"] == f"{expected_float_ctl} --active-window scratchpad-hide"
              assert find_entry(float_menu, "s")["cmd"] == f"{expected_float_ctl} --active-window scratchpad-toggle"
              assert "switch-focus-between-floating-and-tiling" in find_entry(float_menu, "Tab")["cmd"]

              cap_menu = find_entry(wk_cfg["menu"], "c")["submenu"]
              assert find_entry(cap_menu, "a")["cmd"].startswith(f"{expected_cap_wrap} ")

              sys_more = find_entry(find_entry(wk_cfg["menu"], "s")["submenu"], "m")["submenu"]
              has_energy = any(e.get("key") == "e" for e in sys_more)
              assert has_energy == (host in {"torvalds", "turing"}), (host, has_energy)

              # Headless real-binary validation of every menu page (zero Pango warnings).
              with tempfile.TemporaryDirectory() as tmp:
                  cfg_dir = Path(tmp) / "wlr-which-key"
                  cfg_dir.mkdir()
                  (cfg_dir / "config.yaml").symlink_to(wk_path)
                  env = dict(
                      os.environ,
                      XDG_CONFIG_HOME=tmp,
                      XDG_CACHE_HOME=tmp,
                      FONTCONFIG_FILE=fontconfig_file,
                  )
                  for page_path in all_paths:
                      seq = f"{page_path} Escape".strip()
                      res = subprocess.run(
                          [wlr_which_key_bin, "-k", seq],
                          env=env,
                          capture_output=True,
                          text=True,
                      )
                      assert res.returncode == 0, (host, seq, res.returncode, res.stderr)
                      assert "Pango-WARNING" not in res.stderr, (host, seq, res.stderr)
                      assert res.stderr.strip() == "", (host, seq, res.stderr)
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
          printf '%s\n' "$help_out" | grep -Fq -- '--active-window'
          for cmd in float toggle reset corner float-hide pip-hide pip-focus scratchpad-toggle scratchpad-hide; do
            printf '%s\n' "$help_out" | grep -Eq "(^|[^A-Za-z0-9_-])$cmd([^A-Za-z0-9_-]|$)"
          done

          touch "$out"
        '';
}
