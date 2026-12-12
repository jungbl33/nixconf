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

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        sysCfg = host.config;
        home = sysCfg.home-manager.users.jungblee;
        sysNiri = sysCfg.programs.niri.package;
        hmNiri = home.wayland.windowManager.niri.package;
        portal = sysCfg.xdg.portal.config.niri or { };
      in
      lib.optional (!(sysCfg.programs.niri.enable or false)) "${name}-niri-disabled"
      ++ lib.optional (sysNiri.outPath != hmNiri.outPath) "${name}-niri-package-mismatch"
      ++ lib.optional (!lib.hasInfix "unstable" (sysNiri.version or "")) "${name}-niri-not-unstable"
      ++ lib.optional (
        (portal."org.freedesktop.impl.portal.GlobalShortcuts" or null) != "gnome"
      ) "${name}-global-shortcuts-portal-missing"
    ) workstations
  );

  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  validatedNiriConfig = torvaldsHome.xdg.configFile."niri/config.kdl".source;
in
{
  niri-contract =
    pkgs.runCommand "niri-contract"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        ${
          if workstationFailures == [ ] then
            ""
          else
            throw "Niri contract failed: ${lib.concatStringsSep ", " workstationFailures}"
        }

        python3 - ${validatedNiriConfig} <<'PY'
        import pathlib, re, sys

        kdl = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")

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

        binds = extract_block(kdl, r"^\s*binds\s*\{")

        mod_block = extract_block(binds, r"^\s*Mod\s*\{")
        mod_release = extract_block(mod_block, r"^\s*release\s*\{")
        assert re.search(r"\btoggle-overview\b", mod_release), mod_release

        mod_v = extract_block(binds, r"^\s*Mod\+V\b[^\{]*\{")
        v_press = extract_block(mod_v, r"^\s*press\s*\{")
        v_release = extract_block(mod_v, r"^\s*release\s*\{")
        assert re.search(r'wpctl"\s+"set-mute"\s+"@DEFAULT_AUDIO_SOURCE@"\s+"0"', v_press), v_press
        assert re.search(r'wpctl"\s+"set-mute"\s+"@DEFAULT_AUDIO_SOURCE@"\s+"1"', v_release), v_release

        tiling_bind = extract_block(binds, r"^\s*Mod\+Ctrl\+U\b[^\{]*\{")
        floating_bind = extract_block(binds, r"^\s*Mod\+Ctrl\+I\b[^\{]*\{")
        assert re.search(r"\bmove-window-to-tiling\b", tiling_bind), tiling_bind
        assert re.search(r"\bmove-window-to-floating\b", floating_bind), floating_bind
        PY

        touch "$out"
      '';
}
