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
      ++ lib.optional (!lib.hasInfix "unstable" (sysNiri.version or "")) "${name}-niri-not-unstable"
      ++ lib.optional (
        (portal."org.freedesktop.impl.portal.GlobalShortcuts" or null) != "gnome"
      ) "${name}-global-shortcuts-portal-missing"
      ++ lib.optional (niriFloatCtlPkgs == [ ]) "${name}-niri-float-ctl-missing"
      ++ lib.optional (builtins.length niriusPkgs != 1) "${name}-nirius-count-invalid"
      ++ lib.optional (
        niriusdExe == "" || niriusdStartupEntries != [ [ niriusdExe ] ]
      ) "${name}-niriusd-startup-invalid"
    ) workstations
  );

  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  validatedNiriConfig = torvaldsHome.xdg.configFile."niri/config.kdl".source;
  torvaldsNiriFloatCtl = builtins.head (
    builtins.filter (pkg: (lib.getName pkg) == "niri-float-ctl") torvaldsHome.home.packages
  );
  torvaldsNirius = builtins.head (
    builtins.filter (pkg: (pkg.pname or null) == "nirius") torvaldsHome.home.packages
  );

  testNiriFloatCtlPy = pkgs.writeText "test-niri-float-ctl.py" ''
    import json
    import os
    import pathlib
    import socket
    import subprocess
    import sys
    import tempfile
    import threading

    bin_path = sys.argv[1]


    def run_ctl(args, env):
        return subprocess.run(
            [bin_path, *args],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )


    class MockDesktop:
        def __init__(self, niri_sock, nirius_sock):
            self.niri_sock = str(niri_sock)
            self.nirius_sock = str(nirius_sock)
            self.niri_reqs = []
            self.nirius_reqs = []
            self.scratchpad_ids = []
            self.state = {
                "output_w": 1920.0,
                "output_h": 1080.0,
                "bar_h": 33.0,
                "workspaces": [
                    {"id": 1, "idx": 1, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": True, "is_focused": True},
                    {"id": 9, "idx": 9, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": False, "is_focused": False},
                ],
                "windows": [],
            }
            self.stop = threading.Event()
            self._niri_srv = self._bind(self.niri_sock)
            self._nirius_srv = self._bind(self.nirius_sock)
            self._t1 = threading.Thread(target=self._serve_niri, daemon=True)
            self._t2 = threading.Thread(target=self._serve_nirius, daemon=True)
            self._t1.start()
            self._t2.start()

        @staticmethod
        def _bind(path):
            srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            srv.bind(path)
            srv.listen(16)
            srv.settimeout(0.05)
            return srv

        def close(self):
            self.stop.set()
            self._niri_srv.close()
            self._nirius_srv.close()
            self._t1.join(timeout=2)
            self._t2.join(timeout=2)

        def _win(self, wid):
            for w in self.state["windows"]:
                if w["id"] == wid:
                    return w
            return None

        def _focused_win(self):
            for w in self.state["windows"]:
                if w.get("is_focused"):
                    return w
            return None

        def _focused_ws_id(self):
            for ws in self.state["workspaces"]:
                if ws.get("is_focused"):
                    return ws["id"]
            return 1

        def _handle_niri_req(self, req):
            self.niri_reqs.append(req)
            if req == "FocusedWindow":
                return {"Ok": {"FocusedWindow": self._focused_win()}}
            if req == "Windows":
                return {"Ok": {"Windows": self.state["windows"]}}
            if req == "Workspaces":
                return {"Ok": {"Workspaces": self.state["workspaces"]}}
            if req == "FocusedOutput":
                return {
                    "Ok": {
                        "FocusedOutput": {
                            "name": "eDP-1",
                            "make": "Mock",
                            "model": "Panel",
                            "serial": None,
                            "physical_size": None,
                            "modes": [],
                            "current_mode": None,
                            "is_custom_mode": False,
                            "vrr_supported": False,
                            "vrr_enabled": False,
                            "logical": {
                                "x": 0,
                                "y": 0,
                                "width": int(self.state["output_w"]),
                                "height": int(self.state["output_h"]),
                                "scale": 1.0,
                                "transform": "Normal",
                            },
                        }
                    }
                }
            if isinstance(req, dict) and "Action" in req:
                act = req["Action"]
                if "MoveWindowToFloating" in act:
                    wid = act["MoveWindowToFloating"].get("id")
                    w = self._win(wid)
                    if w is not None:
                        w["is_floating"] = True
                        if "restored_pos" in w:
                            w["layout"]["tile_pos_in_workspace_view"] = list(w["restored_pos"])
                elif "MoveFloatingWindow" in act:
                    m = act["MoveFloatingWindow"]
                    w = self._win(m.get("id"))
                    if w is not None:
                        cur = list(w["layout"].get("tile_pos_in_workspace_view") or [0.0, 0.0])
                        avail_w = self.state["output_w"]
                        avail_h = self.state["output_h"] - self.state["bar_h"]
                        for axis_idx, key, span, base in (
                            (0, "x", avail_w, 0.0),
                            (1, "y", avail_h, self.state["bar_h"]),
                        ):
                            chg = m.get(key) or {}
                            if "SetProportion" in chg:
                                cur[axis_idx] = base + span * (float(chg["SetProportion"]) / 100.0)
                            elif "SetFixed" in chg:
                                cur[axis_idx] = base + float(chg["SetFixed"])
                            elif "AdjustFixed" in chg:
                                cur[axis_idx] += float(chg["AdjustFixed"])
                        w["layout"]["tile_pos_in_workspace_view"] = cur
                        w["restored_pos"] = list(cur)
                elif "MoveWindowToWorkspace" in act:
                    mv = act["MoveWindowToWorkspace"]
                    w = self._win(mv.get("window_id"))
                    if w is not None:
                        w["workspace_id"] = mv["reference"]["Id"]
                        if not mv.get("focus", True) and w.get("is_focused"):
                            w["is_focused"] = False
                        elif mv.get("focus", False):
                            for other in self.state["windows"]:
                                other["is_focused"] = False
                            w["is_focused"] = True
                elif "FocusTiling" in act:
                    fws = self._focused_ws_id()
                    for w in self.state["windows"]:
                        w["is_focused"] = False
                    for w in self.state["windows"]:
                        if w["workspace_id"] == fws and not w["is_floating"]:
                            w["is_focused"] = True
                            break
                return {"Ok": "Handled"}
            return {"Err": f"unexpected request: {req!r}"}

        def _serve_niri(self):
            while not self.stop.is_set():
                try:
                    conn, _ = self._niri_srv.accept()
                except TimeoutError:
                    continue
                except OSError:
                    break
                with conn:
                    reader = conn.makefile("r", encoding="utf-8")
                    for line in reader:
                        line = line.strip()
                        if not line:
                            continue
                        resp = self._handle_niri_req(json.loads(line))
                        conn.sendall((json.dumps(resp) + "\n").encode("utf-8"))

        def _serve_nirius(self):
            while not self.stop.is_set():
                try:
                    conn, _ = self._nirius_srv.accept()
                except TimeoutError:
                    continue
                except OSError:
                    break
                with conn:
                    chunks = []
                    while True:
                        buf = conn.recv(4096)
                        if not buf:
                            break
                        chunks.append(buf)
                    raw = b"".join(chunks).decode("utf-8").strip()
                    if not raw:
                        continue
                    cmd = json.loads(raw)
                    self.nirius_reqs.append(cmd)
                    if cmd == "ListScratchpad":
                        text = "\n".join(
                            f"id: {i}, app-id: Some(\"app\"), title: Some(\"t\"), on workspace: Some(1)"
                            for i in self.scratchpad_ids
                        )
                        resp = {"Ok": text}
                    elif isinstance(cmd, dict) and "ScratchpadToggle" in cmd:
                        wid = cmd["ScratchpadToggle"].get("id")
                        if wid in self.scratchpad_ids:
                            self.scratchpad_ids.remove(wid)
                        else:
                            self.scratchpad_ids.append(wid)
                        resp = {"Ok": f"Added window {wid} to scratchpad (no move)."}
                    elif cmd == "ScratchpadHideAll":
                        for wid in self.scratchpad_ids:
                            w = self._win(wid)
                            if w is not None:
                                w["workspace_id"] = 9
                        resp = {"Ok": f"Moved {len(self.scratchpad_ids)} scratchpad windows."}
                    elif cmd == "ScratchpadShowAll":
                        fws = self._focused_ws_id()
                        for wid in self.scratchpad_ids:
                            w = self._win(wid)
                            if w is not None:
                                w["workspace_id"] = fws
                        resp = {"Ok": f"Moved {len(self.scratchpad_ids)} scratchpad windows."}
                    else:
                        resp = {"Err": f"unexpected nirius cmd: {cmd!r}"}
                    conn.sendall(json.dumps(resp).encode("utf-8"))


    def make_win(wid, app_id="Alacritty", title="term", ws=1, focused=False, floating=False, pos=None):
        return {
            "id": wid,
            "app_id": app_id,
            "title": title,
            "pid": 1000 + wid,
            "workspace_id": ws,
            "is_focused": focused,
            "is_floating": floating,
            "is_urgent": False,
            "layout": {
                "pos_in_scrolling_layout": None if floating else [1, 1],
                "tile_size": [1000.0, 700.0],
                "window_size": [1000, 700],
                "tile_pos_in_workspace_view": pos,
            },
        }


    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        niri_sock = root / "niri.sock"
        nirius_sock = root / "nirius.sock"
        state_file = root / "state.json"

        env = dict(
            os.environ,
            NIRI_SOCKET=str(niri_sock),
            NIRI_FLOAT_CTL_NIRIUS_SOCK=str(nirius_sock),
            NIRI_FLOAT_CTL_STATE=str(state_file),
        )

        # Case 8: CLI usage / bad args.
        res_help = run_ctl(["--help"], env)
        assert res_help.returncode == 0, res_help.stderr
        assert run_ctl([], env).returncode == 2
        assert run_ctl(["--bogus"], env).returncode == 2

        desk = MockDesktop(niri_sock, nirius_sock)
        try:
            # Case 1: First float applies 60% x 70%, 20% x 15% pos, zero cascade adjust, and registers in niriusd.
            desk.state["windows"] = [
                make_win(10, focused=True, floating=False),
                make_win(30, focused=False, floating=False, pos=[0.0, 33.0]),
            ]
            res1 = run_ctl(["float"], env)
            assert res1.returncode == 0, res1.stderr
            acts1 = [r["Action"] for r in desk.niri_reqs if isinstance(r, dict) and "Action" in r]
            assert acts1 == [
                {"MoveWindowToFloating": {"id": 10}},
                {"SetWindowWidth": {"id": 10, "change": {"SetProportion": 60.0}}},
                {"SetWindowHeight": {"id": 10, "change": {"SetProportion": 70.0}}},
                {"MoveFloatingWindow": {"id": 10, "x": {"SetProportion": 20.0}, "y": {"SetProportion": 15.0}}},
            ], acts1
            assert 10 in desk.scratchpad_ids, desk.scratchpad_ids

            # Case 2: Second float dodges window 10 and ignores PiP window positioned right on +44,+44 offset.
            pos10 = list(desk._win(10)["layout"]["tile_pos_in_workspace_view"])
            desk.state["windows"][0]["is_focused"] = False
            desk.state["windows"].extend([
                make_win(99, app_id="zen", title="Picture-in-Picture", floating=True, pos=[pos10[0] + 44.0, pos10[1] + 44.0]),
                make_win(11, focused=True, floating=False),
            ])
            desk.niri_reqs.clear()
            res2 = run_ctl(["float"], env)
            assert res2.returncode == 0, res2.stderr
            pos11 = desk._win(11)["layout"]["tile_pos_in_workspace_view"]
            assert abs(pos11[0] - (pos10[0] + 44.0)) < 1.0 and abs(pos11[1] - (pos10[1] + 44.0)) < 1.0, (pos10, pos11)
            assert 11 in desk.scratchpad_ids

            # Case 3: Re-floating window 10 preserves size (no SetWindowWidth/Height) and nudges away from colliding peer 11.
            w10 = desk._win(10)
            w10["is_floating"] = False
            w10["is_focused"] = True
            w10["restored_pos"] = list(pos11)
            desk._win(11)["is_focused"] = False
            desk.niri_reqs.clear()
            res3 = run_ctl(["float"], env)
            assert res3.returncode == 0, res3.stderr
            acts3 = [list(r["Action"].keys())[0] for r in desk.niri_reqs if isinstance(r, dict) and "Action" in r]
            assert "SetWindowWidth" not in acts3 and "SetWindowHeight" not in acts3, acts3
            assert "MoveFloatingWindow" in acts3, acts3
            pos10_after = w10["layout"]["tile_pos_in_workspace_view"]
            assert abs(pos10_after[0] - pos11[0]) >= 36.0 or abs(pos10_after[1] - pos11[1]) >= 36.0, (pos10_after, pos11)

            # Case 4: PiP window float never resizes, cascades, or registers in niriusd.
            w10["is_focused"] = False
            desk.state["windows"].append(make_win(12, app_id="zen", title="화면 속 화면", focused=True, floating=False))
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res4 = run_ctl(["float"], env)
            assert res4.returncode == 0, res4.stderr
            acts4 = [list(r["Action"].keys())[0] for r in desk.niri_reqs if isinstance(r, dict) and "Action" in r]
            assert acts4 == ["MoveWindowToFloating"], acts4
            assert desk.nirius_reqs == [], desk.nirius_reqs

            # Case 5a: toggle-hide registers unregistered floating window 20, hides all non-PiP floats, keeps PiP, keeps tiling focus.
            desk._win(12)["is_focused"] = False
            desk._win(30)["is_focused"] = True
            desk.state["windows"].append(make_win(20, app_id="zen", title="Little Zen", focused=False, floating=True, pos=[100.0, 100.0]))
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res5a = run_ctl(["toggle-hide"], env)
            assert res5a.returncode == 0, res5a.stderr
            assert set(desk.scratchpad_ids) == {10, 11, 20}, desk.scratchpad_ids
            toggled_ids = [c["ScratchpadToggle"]["id"] for c in desk.nirius_reqs if isinstance(c, dict) and "ScratchpadToggle" in c]
            assert toggled_ids == [20], toggled_ids
            assert "ScratchpadHideAll" in desk.nirius_reqs
            assert desk._win(10)["workspace_id"] == 9 and desk._win(20)["workspace_id"] == 9
            assert desk._win(12)["workspace_id"] == 1
            assert not any("FocusTiling" in r.get("Action", {}) for r in desk.niri_reqs if isinstance(r, dict))

            # Case 6: toggle-hide when 0 non-PiP floats visible restores via ScratchpadShowAll.
            desk.nirius_reqs.clear()
            res6 = run_ctl(["toggle-hide"], env)
            assert res6.returncode == 0, res6.stderr
            assert desk.nirius_reqs == ["ListScratchpad", "ScratchpadShowAll"], desk.nirius_reqs
            assert desk._win(10)["workspace_id"] == 1 and desk._win(20)["workspace_id"] == 1

            # Case 5b: toggle-hide when a floating window had focus calls FocusTiling.
            desk._win(30)["is_focused"] = False
            desk._win(10)["is_focused"] = True
            desk.niri_reqs.clear()
            res5b = run_ctl(["toggle-hide"], env)
            assert res5b.returncode == 0, res5b.stderr
            assert any("FocusTiling" in r.get("Action", {}) for r in desk.niri_reqs if isinstance(r, dict)), desk.niri_reqs
            assert desk._win(30)["is_focused"] is True

            # Restore before Case 6b.
            assert run_ctl(["toggle-hide"], env).returncode == 0

            # Case 6b: Re-tiled windows are pruned from niriusd scratchpad on hide and restore.
            desk._win(10)["is_floating"] = False
            desk._win(10)["is_focused"] = True
            desk._win(30)["is_focused"] = False
            assert run_ctl(["toggle-hide"], env).returncode == 0
            assert 10 not in desk.scratchpad_ids, desk.scratchpad_ids
            assert set(desk.scratchpad_ids) == {11, 20}, desk.scratchpad_ids
            assert desk._win(10)["workspace_id"] == 1
            assert desk._win(11)["workspace_id"] == 9 and desk._win(20)["workspace_id"] == 9

            desk.nirius_reqs.clear()
            assert run_ctl(["toggle-hide"], env).returncode == 0
            assert "ScratchpadShowAll" in desk.nirius_reqs, desk.nirius_reqs
            assert desk._win(11)["workspace_id"] == 1 and desk._win(20)["workspace_id"] == 1
            assert desk._win(10)["workspace_id"] == 1

            desk._win(11)["is_floating"] = False
            desk._win(20)["is_floating"] = False
            desk.nirius_reqs.clear()
            assert run_ctl(["toggle-hide"], env).returncode == 0
            assert desk.scratchpad_ids == [], desk.scratchpad_ids
            assert "ScratchpadShowAll" not in desk.nirius_reqs, desk.nirius_reqs

            for wid in (10, 11, 20):
                desk._win(wid)["is_floating"] = True

            # Case 7: Fallback when niriusd socket is unavailable moves to bottom workspace & restores cleanly.
            no_nirius_env = dict(env, NIRI_FLOAT_CTL_NIRIUS_SOCK=str(root / "missing.sock"))
            desk._win(30)["is_focused"] = False
            desk._win(10)["is_focused"] = True
            assert run_ctl(["toggle-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 9 and desk._win(11)["workspace_id"] == 9 and desk._win(20)["workspace_id"] == 9
            assert desk._win(12)["workspace_id"] == 1
            assert desk._win(30)["is_focused"] is True

            assert run_ctl(["toggle-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1 and desk._win(20)["workspace_id"] == 1
            assert desk._win(20)["is_focused"] is True
        finally:
            desk.close()

    print("NIRI_FLOAT_CTL_TESTS_PASSED")
  '';
in
{
  niri-contract =
    pkgs.runCommand "niri-contract"
      {
        nativeBuildInputs = [
          pkgs.gnugrep
          pkgs.python3
          torvaldsNirius
        ];
      }
      ''
        ${
          if workstationFailures == [ ] then
            ""
          else
            throw "Niri contract failed: ${lib.concatStringsSep ", " workstationFailures}"
        }

        test -s ${validatedNiriConfig}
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

        float_bind = extract_block(binds, r"^\s*Mod\+Ctrl\+I\b[^\{]*\{")
        toggle_hide_bind = extract_block(binds, r"^\s*Mod\+Shift\+I\b[^\{]*\{")
        assert re.search(r'niri-float-ctl"\s+"float"', float_bind), float_bind
        assert re.search(r'niri-float-ctl"\s+"toggle-hide"', toggle_hide_bind), toggle_hide_bind

        niriusd_lines = [
            line for line in kdl.splitlines()
            if line.startswith("spawn-at-startup ") and line.rstrip().endswith('/niriusd"')
        ]
        assert len(niriusd_lines) == 1, niriusd_lines
        PY

        nirius scratchpad-toggle --help | grep -Fq -- '--id'
        nirius scratchpad-hide-all --help >/dev/null

        python3 ${testNiriFloatCtlPy} ${lib.escapeShellArg (lib.getExe' torvaldsNiriFloatCtl "niri-float-ctl")} \
          | grep -Fqx "NIRI_FLOAT_CTL_TESTS_PASSED"

        touch "$out"
      '';
}
