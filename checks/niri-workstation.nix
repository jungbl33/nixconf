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
  torvaldsZen = lib.findFirst (
    pkg: (pkg.pname or null) == "zen-browser"
  ) (throw "torvalds missing zen-browser") torvalds.config.hjem.users.jungblee.packages;
  expectedZenExe = lib.getExe' torvaldsZen "zen";
  kdlConfigs = lib.mapAttrsToList (
    name: host: "${name}=${host.config.hjem.users.jungblee.xdg.config.files."niri/config.kdl".source}"
  ) workstations;
in
pkgs.runCommand "workstation-niri-rules-contract"
  {
    nativeBuildInputs = [
      (pkgs.python3.withPackages (ps: [ ps.kdl-py ]))
    ];
  }
  ''
    python3 - ${lib.escapeShellArg expectedZenExe} ${lib.escapeShellArgs kdlConfigs} <<'PY'
    import re
    import sys
    from pathlib import Path
    import kdl

    expected_zen_exe = sys.argv[1]

    def match_props(rule):
        return [dict(n.props) for n in rule.nodes if n.name == "match"]

    def prop_bool(rule, key, default=False):
        for n in rule.nodes:
            if n.name == key and n.args:
                return bool(n.args[0])
        return default

    def prop_num(rule, key):
        for n in rule.nodes:
            if n.name == key and n.args:
                return n.args[0]
        return None

    for arg in sys.argv[2:]:
        host, kdl_path = arg.split("=", 1)
        doc = kdl.parse(Path(kdl_path).read_text(encoding="utf-8"))
        rules = [n for n in doc.nodes if n.name == "window-rule"]

        pip_indices = []
        for idx, rule in enumerate(rules):
            matches = match_props(rule)
            if (
                prop_bool(rule, "open-floating", False)
                and not prop_bool(rule, "open-focused", True)
                and prop_num(rule, "opacity") == 1.0
                and any(
                    m.get("app-id") == "(firefox|zen)$"
                    and m.get("title") == "^(Picture-in-Picture|화면 속 화면)$"
                    for m in matches
                )
            ):
                pip_indices.append(idx)

        assert pip_indices, f"{host}: pip-rule-missing"
        last_pip = pip_indices[-1]
        for idx, rule in enumerate(rules):
            if idx <= last_pip:
                continue
            op = prop_num(rule, "opacity")
            if op is not None and op != 1.0:
                matches = match_props(rule)
                if not any(("app-id" in m or "title" in m) for m in matches):
                    raise AssertionError(f"{host}: pip-opacity-overridden-by-later-rule")

        assert any(
            prop_bool(r, "open-floating", False)
            and any(m.get("app-id") == "^zen$" and "Little Zen" in str(m.get("title", "")) for m in match_props(r))
            for r in rules
        ), f"{host}: little-zen-rule-missing"

        assert any(
            prop_bool(r, "open-floating", False)
            and any(m.get("app-id") == r"^dev\.noctalia\.luciole-chooser$" for m in match_props(r))
            for r in rules
        ), f"{host}: luciole-chooser-rule-missing"

        binds_nodes = [n for n in doc.nodes if n.name == "binds"]
        assert len(binds_nodes) == 1, (host, binds_nodes)
        binds = {n.name: n for n in binds_nodes[0].nodes}

        mod_b = binds.get("Mod+B")
        mod_shift_b = binds.get("Mod+Shift+B")
        assert mod_b is not None and mod_shift_b is not None, f"{host}: little-zen-binding-missing"
        mod_b_spawn = next((n.args for n in mod_b.nodes if n.name == "spawn"), [])
        mod_shift_b_spawn = next((n.args for n in mod_shift_b.nodes if n.name == "spawn"), [])
        assert mod_b_spawn == [expected_zen_exe], (host, mod_b_spawn, expected_zen_exe)
        assert len(mod_shift_b_spawn) == 2 and mod_shift_b_spawn[0] == expected_zen_exe, (
            host,
            mod_shift_b_spawn,
            expected_zen_exe,
        )
        assert re.match(r"^https://[^/?#]+(/.*)?$", mod_shift_b_spawn[1]), (host, mod_shift_b_spawn)
        assert mod_shift_b.props.get("repeat") is False, (host, mod_shift_b.props)
    PY
    touch "$out"
  ''
