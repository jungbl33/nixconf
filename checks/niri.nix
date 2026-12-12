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
      ++ lib.optional (
        niriusdExe == "" || niriusdStartupEntries != [ [ niriusdExe ] ]
      ) "${name}-niriusd-startup-invalid"
    ) workstations
  );

  validatedNiriConfigs = lib.mapAttrsToList (
    name: host:
    "${name}=${host.config.home-manager.users.jungblee.xdg.configFile."niri/config.kdl".source}"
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
            pkgs.python3
            torvaldsNirius
          ];
        }
        ''
          python3 - ${lib.escapeShellArgs validatedNiriConfigs} <<'PY'
          import pathlib, re, sys

          def extract_block(text: str, header_pattern: str) -> str:
              m = re.search(header_pattern, text, re.MULTILINE)
              assert m, f"missing KDL block: {header_pattern}"
              start = text.find("{", m.end() - 1)
              assert start != -1
              depth, i, in_str, esc = 0, start, False, False
              while i < len(text):
                  ch = text[i]
                  if in_str:
                      if esc:
                          esc = False
                      elif ch == "\\":
                          esc = True
                      elif ch == '"':
                          in_str = False
                  else:
                      if ch == '"':
                          in_str = True
                      elif ch == "{":
                          depth += 1
                      elif ch == "}":
                          depth -= 1
                          if depth == 0:
                              return text[start + 1 : i]
                  i += 1
              raise AssertionError(f"unclosed KDL block: {header_pattern}")

          assert len(sys.argv) == 4, sys.argv
          for arg in sys.argv[1:]:
              host, path = arg.split("=", 1)
              kdl = pathlib.Path(path).read_text(encoding="utf-8")
              binds = extract_block(kdl, r"^\s*binds\s*\{")

              mod_block = extract_block(binds, r"^\s*Mod\s*\{")
              mod_release = extract_block(mod_block, r"^\s*release\s*\{")
              assert re.search(r"\btoggle-overview\b", mod_release), (host, mod_release)

              mod_v = extract_block(binds, r"^\s*Mod\+V\b[^\{]*\{")
              v_press = extract_block(mod_v, r"^\s*press\s*\{")
              v_release = extract_block(mod_v, r"^\s*release\s*\{")
              assert re.search(r'wpctl"\s+"set-mute"\s+"@DEFAULT_AUDIO_SOURCE@"\s+"0"', v_press), (host, v_press)
              assert re.search(r'wpctl"\s+"set-mute"\s+"@DEFAULT_AUDIO_SOURCE@"\s+"1"', v_release), (host, v_release)

              float_bind = extract_block(binds, r"^\s*Mod\+Ctrl\+I\b[^\{]*\{")
              float_hide_bind = extract_block(binds, r"^\s*Mod\+Shift\+I\b[^\{]*\{")
              scratchpad_toggle_bind = extract_block(binds, r"^\s*Mod\+Alt\+I\b[^\{]*\{")
              scratchpad_hide_bind = extract_block(binds, r"^\s*Mod\+Alt\+Shift\+I\b[^\{]*\{")
              assert re.search(r'niri-float-ctl"\s+"float"', float_bind), (host, float_bind)
              assert re.search(r'niri-float-ctl"\s+"float-hide"', float_hide_bind), (host, float_hide_bind)
              assert re.search(r'niri-float-ctl"\s+"scratchpad-toggle"', scratchpad_toggle_bind), (host, scratchpad_toggle_bind)
              assert re.search(r'niri-float-ctl"\s+"scratchpad-hide"', scratchpad_hide_bind), (host, scratchpad_hide_bind)
          PY

          nirius scratchpad-toggle --help | grep -Fq -- '--id'
          nirius scratchpad-remove --help | grep -Fq -- '--id'
          nirius scratchpad-hide-all --help >/dev/null
          nirius float-park --help | grep -Fq -- '--home-ws-id'
          nirius float-restore --help | grep -Fq -- '--ws-id'
          nirius float-restore --help | tr '\n' ' ' | grep -Fq 'Only if none match'
          nirius list-parked-floats --help >/dev/null

          python3 ${./niri-float-ctl-test.py} ${lib.escapeShellArg (lib.getExe' torvaldsNiriFloatCtl "niri-float-ctl")} \
            | grep -Fqx "NIRI_FLOAT_CTL_TESTS_PASSED"

          touch "$out"
        '';
}
