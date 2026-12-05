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
            self.hidden_scratchpad_ids = set()
            self.parked_floats = {}
            self.legacy_nirius = False
            self.state = {
                "output_w": 1920.0,
                "output_h": 1080.0,
                "bar_h": 33.0,
                "workspaces": [
                    {"id": 1, "idx": 1, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": True, "is_focused": True},
                    {"id": 2, "idx": 2, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": False, "is_focused": False},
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
                        no_move = cmd["ScratchpadToggle"].get("no_move", False)
                        self.parked_floats.pop(wid, None)
                        if wid in self.scratchpad_ids:
                            self.scratchpad_ids.remove(wid)
                            self.hidden_scratchpad_ids.discard(wid)
                            resp = {"Ok": f"Removed window {wid} from scratchpad."}
                        else:
                            self.scratchpad_ids.append(wid)
                            if no_move:
                                self.hidden_scratchpad_ids.discard(wid)
                                resp = {"Ok": f"Added window {wid} to scratchpad (no move)."}
                            else:
                                self.hidden_scratchpad_ids.add(wid)
                                all_parked = set(self.hidden_scratchpad_ids) | set(self.parked_floats.keys())
                                for hwid in all_parked:
                                    w = self._win(hwid)
                                    if w is not None:
                                        w["is_floating"] = True
                                        w["workspace_id"] = 9
                                        if w.get("is_focused"):
                                            w["is_focused"] = False
                                resp = {"Ok": f"Moved {len(all_parked)} scratchpad windows."}
                    elif cmd == "ScratchpadHideAll":
                        for wid in self.scratchpad_ids:
                            self.hidden_scratchpad_ids.add(wid)
                        all_parked = set(self.hidden_scratchpad_ids) | set(self.parked_floats.keys())
                        for wid in all_parked:
                            w = self._win(wid)
                            if w is not None:
                                w["workspace_id"] = 9
                                if w.get("is_focused"):
                                    w["is_focused"] = False
                        resp = {"Ok": f"Moved {len(all_parked)} scratchpad windows."}
                    elif cmd == "ScratchpadShowAll":
                        fws = self._focused_ws_id()
                        self.hidden_scratchpad_ids.clear()
                        for wid in self.scratchpad_ids:
                            w = self._win(wid)
                            if w is not None:
                                w["workspace_id"] = fws
                                for other in self.state["windows"]:
                                    other["is_focused"] = False
                                w["is_focused"] = True
                        resp = {"Ok": f"Moved {len(self.scratchpad_ids)} scratchpad windows."}
                    elif self.legacy_nirius and (
                        cmd == "ListParkedFloats"
                        or (isinstance(cmd, dict) and ("FloatPark" in cmd or "FloatRestore" in cmd))
                    ):
                        resp = {"Err": "unknown variant"}
                    elif cmd == "ListParkedFloats":
                        text = "\n".join(
                            f"id: {wid}, home-workspace: {home_ws}, on workspace: Some({(self._win(wid) or {}).get('workspace_id')})"
                            for wid, home_ws in self.parked_floats.items()
                        )
                        resp = {"Ok": text}
                    elif isinstance(cmd, dict) and "FloatPark" in cmd:
                        fp = cmd["FloatPark"]
                        home_ws = fp["home_ws_id"]
                        for wid in fp["ids"]:
                            if wid not in self.scratchpad_ids:
                                self.parked_floats[wid] = home_ws
                        all_parked = set(self.hidden_scratchpad_ids) | set(self.parked_floats.keys())
                        for pwid in all_parked:
                            w = self._win(pwid)
                            if w is not None:
                                w["is_floating"] = True
                                w["workspace_id"] = 9
                                if w.get("is_focused"):
                                    w["is_focused"] = False
                        resp = {"Ok": f"Moved {len(all_parked)} scratchpad windows."}
                    elif isinstance(cmd, dict) and "FloatRestore" in cmd:
                        target_ws = cmd["FloatRestore"].get("ws_id") or self._focused_ws_id()
                        live_ws_ids = {ws["id"] for ws in self.state["workspaces"]}
                        matching = [
                            w["id"] for w in self.state["windows"]
                            if self.parked_floats.get(w["id"]) == target_ws
                        ]
                        if matching:
                            to_restore = matching
                        else:
                            to_restore = [
                                w["id"] for w in self.state["windows"]
                                if w["id"] in self.parked_floats and self.parked_floats[w["id"]] not in live_ws_ids
                            ]
                        for wid in to_restore:
                            self.parked_floats.pop(wid, None)
                            w = self._win(wid)
                            if w is not None:
                                w["workspace_id"] = target_ws
                                for other in self.state["windows"]:
                                    other["is_focused"] = False
                                w["is_focused"] = True
                        resp = {"Ok": f"Restored {len(to_restore)} parked floating windows."}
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
            def collides(p1, p2):
                return abs(p1[0] - p2[0]) < 36.0 and abs(p1[1] - p2[1]) < 36.0

            # Case 1: First float applies 60% x 70%, 20% x 15% pos, zero cascade adjust, and never touches niriusd.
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
            assert desk.nirius_reqs == [], desk.nirius_reqs
            assert desk.scratchpad_ids == [], desk.scratchpad_ids

            # Case 2: Second float dodges window 10, ignores PiP window at +44,+44, and never touches niriusd.
            pos10 = list(desk._win(10)["layout"]["tile_pos_in_workspace_view"])
            desk.state["windows"][0]["is_focused"] = False
            desk.state["windows"].extend([
                make_win(99, app_id="zen", title="Picture-in-Picture", floating=True, pos=[pos10[0] + 44.0, pos10[1] + 44.0]),
                make_win(11, focused=True, floating=False),
            ])
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res2 = run_ctl(["float"], env)
            assert res2.returncode == 0, res2.stderr
            pos11 = list(desk._win(11)["layout"]["tile_pos_in_workspace_view"])
            assert abs(pos11[0] - (pos10[0] + 44.0)) < 1.0 and abs(pos11[1] - (pos10[1] + 44.0)) < 1.0, (pos10, pos11)
            assert desk.nirius_reqs == [], desk.nirius_reqs
            assert desk.scratchpad_ids == [], desk.scratchpad_ids

            # Case 3: Re-floating window 10 preserves size (no SetWindowWidth/Height) and nudges away from colliding peer 11.
            w10 = desk._win(10)
            w10["is_floating"] = False
            w10["is_focused"] = True
            w10["restored_pos"] = list(pos11)
            desk._win(11)["is_focused"] = False
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res3 = run_ctl(["float"], env)
            assert res3.returncode == 0, res3.stderr
            acts3 = [list(r["Action"].keys())[0] for r in desk.niri_reqs if isinstance(r, dict) and "Action" in r]
            assert "SetWindowWidth" not in acts3 and "SetWindowHeight" not in acts3, acts3
            assert "MoveFloatingWindow" in acts3, acts3
            pos10_after = list(w10["layout"]["tile_pos_in_workspace_view"])
            assert not collides(pos10_after, pos11), (pos10_after, pos11)
            assert desk.nirius_reqs == [], desk.nirius_reqs

            # Case 4: PiP window float and scratchpad-toggle never resize, cascade, or register in niriusd.
            w10["is_focused"] = False
            desk.state["windows"].append(make_win(12, app_id="zen", title="화면 속 화면", focused=True, floating=False))
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res4 = run_ctl(["float"], env)
            assert res4.returncode == 0, res4.stderr
            acts4 = [list(r["Action"].keys())[0] for r in desk.niri_reqs if isinstance(r, dict) and "Action" in r]
            assert acts4 == ["MoveWindowToFloating"], acts4
            assert desk.nirius_reqs == [], desk.nirius_reqs

            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res4b = run_ctl(["scratchpad-toggle"], env)
            assert res4b.returncode == 0, res4b.stderr
            assert not any(isinstance(r, dict) and "Action" in r for r in desk.niri_reqs), desk.niri_reqs
            assert desk.nirius_reqs == [], desk.nirius_reqs
            assert 12 not in desk.scratchpad_ids

            # Case 5: scratchpad-hide with 0 scratchpad windows leaves ordinary floating windows untouched.
            desk._win(12)["is_focused"] = False
            desk._win(30)["is_focused"] = True
            desk.state["windows"].append(make_win(20, app_id="zen", title="Little Zen", focused=False, floating=True, pos=[100.0, 100.0]))
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res5 = run_ctl(["scratchpad-hide"], env)
            assert res5.returncode == 0, res5.stderr
            assert desk.scratchpad_ids == [], desk.scratchpad_ids
            assert desk.nirius_reqs == ["ListScratchpad"], desk.nirius_reqs
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1 and desk._win(20)["workspace_id"] == 1

            # Case 6: scratchpad-toggle on tiled window 40 floats with default size, stashes only 40, focuses tiling,
            # and never moves another visible scratchpad window when enrolling window 20.
            desk._win(30)["is_focused"] = False
            desk.state["windows"].append(make_win(40, app_id="Alacritty", title="sp-term", focused=True, floating=False, pos=[0.0, 33.0]))
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res6a = run_ctl(["scratchpad-toggle"], env)
            assert res6a.returncode == 0, res6a.stderr
            assert desk.scratchpad_ids == [40], desk.scratchpad_ids
            assert desk._win(40)["is_floating"] is True
            assert desk._win(40)["workspace_id"] == 9
            assert desk._win(30)["is_focused"] is True
            acts6a = [list(r["Action"].keys())[0] for r in desk.niri_reqs if isinstance(r, dict) and "Action" in r]
            assert "SetWindowWidth" in acts6a and "SetWindowHeight" in acts6a and "FocusTiling" in acts6a, acts6a
            toggles6a = [c["ScratchpadToggle"] for c in desk.nirius_reqs if isinstance(c, dict) and "ScratchpadToggle" in c]
            assert toggles6a and toggles6a[0]["id"] == 40 and toggles6a[0]["no_move"] is False, toggles6a
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1 and desk._win(20)["workspace_id"] == 1

            # Summon 40 to ws 1, then enroll ordinary float 20: only 20 is stashed, visible 40 stays on ws 1.
            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            assert desk._win(40)["workspace_id"] == 1
            desk._win(40)["is_focused"] = False
            desk._win(20)["is_focused"] = True
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res6b = run_ctl(["scratchpad-toggle"], env)
            assert res6b.returncode == 0, res6b.stderr
            assert desk.scratchpad_ids == [40, 20], desk.scratchpad_ids
            assert desk._win(20)["workspace_id"] == 9
            assert desk._win(40)["workspace_id"] == 1
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1
            assert desk._win(30)["is_focused"] is True

            # Case 7: scratchpad-hide hides/restores ONLY scratchpad windows, leaving ordinary floats & PiP untouched,
            # and de-overlaps summoned scratchpads against ordinary floats and each other.
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res7a = run_ctl(["scratchpad-hide"], env)
            assert res7a.returncode == 0, res7a.stderr
            assert desk._win(40)["workspace_id"] == 9 and desk._win(20)["workspace_id"] == 9
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1 and desk._win(12)["workspace_id"] == 1
            assert not any("FocusTiling" in r.get("Action", {}) for r in desk.niri_reqs if isinstance(r, dict))

            # Stack both stashed scratchpads on ordinary float 10's coordinates, then restore.
            desk._win(20)["layout"]["tile_pos_in_workspace_view"] = list(pos10_after)
            desk._win(20)["restored_pos"] = list(pos10_after)
            desk._win(40)["layout"]["tile_pos_in_workspace_view"] = list(pos10_after)
            desk._win(40)["restored_pos"] = list(pos10_after)
            res7b = run_ctl(["scratchpad-hide"], env)
            assert res7b.returncode == 0, res7b.stderr
            assert desk._win(20)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk._win(10)["layout"]["tile_pos_in_workspace_view"] == pos10_after
            assert desk._win(11)["layout"]["tile_pos_in_workspace_view"] == pos11
            p20 = desk._win(20)["layout"]["tile_pos_in_workspace_view"]
            p40 = desk._win(40)["layout"]["tile_pos_in_workspace_view"]
            for sp_pos in (p20, p40):
                assert not collides(sp_pos, pos10_after), (sp_pos, pos10_after)
                assert not collides(sp_pos, pos11), (sp_pos, pos11)
            assert not collides(p20, p40), (p20, p40)

            # Focusing a visible scratchpad window and pressing scratchpad-hide returns focus to tiling.
            desk._win(20)["is_focused"] = False
            desk._win(40)["is_focused"] = True
            desk.niri_reqs.clear()
            res7c = run_ctl(["scratchpad-hide"], env)
            assert res7c.returncode == 0, res7c.stderr
            assert any("FocusTiling" in r.get("Action", {}) for r in desk.niri_reqs if isinstance(r, dict)), desk.niri_reqs
            assert desk._win(30)["is_focused"] is True
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1

            # Case 8: scratchpad-toggle on visible scratchpad 40 releases it back to ordinary floating (no_move=True).
            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 40)
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res8 = run_ctl(["scratchpad-toggle"], env)
            assert res8.returncode == 0, res8.stderr
            assert desk.scratchpad_ids == [20], desk.scratchpad_ids
            assert desk._win(40)["workspace_id"] == 1 and desk._win(40)["is_focused"] is True
            assert not any("FocusTiling" in r.get("Action", {}) for r in desk.niri_reqs if isinstance(r, dict))
            toggles8 = [c["ScratchpadToggle"] for c in desk.nirius_reqs if isinstance(c, dict) and "ScratchpadToggle" in c]
            assert any(t["id"] == 40 and t["no_move"] is True for t in toggles8), toggles8

            # Subsequent scratchpad-hide hides only 20, leaving released ordinary float 40 on ws 1.
            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            assert desk._win(20)["workspace_id"] == 9
            assert desk._win(40)["workspace_id"] == 1 and desk._win(10)["workspace_id"] == 1

            # Case 9: Re-tiled window 20 is pruned from niriusd scratchpad on scratchpad-hide.
            desk._win(20)["is_floating"] = False
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 30)
            desk.nirius_reqs.clear()
            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            assert desk.scratchpad_ids == [], desk.scratchpad_ids
            assert "ScratchpadShowAll" not in desk.nirius_reqs, desk.nirius_reqs

            # Case 10: Fallback without niriusd manages scratchpad-toggle + scratchpad-hide cleanly without touching ordinary floats.
            no_nirius_env = dict(env, NIRI_FLOAT_CTL_NIRIUS_SOCK=str(root / "missing.sock"))
            desk._win(20)["is_floating"] = True
            desk._win(20)["workspace_id"] = 1
            desk._win(20)["layout"]["tile_pos_in_workspace_view"] = list(pos10_after)
            desk._win(20)["restored_pos"] = list(pos10_after)
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 20)
            assert run_ctl(["scratchpad-toggle"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 9
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk._win(30)["is_focused"] is True

            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 1 and desk._win(20)["is_focused"] is True
            p20_fb = desk._win(20)["layout"]["tile_pos_in_workspace_view"]
            assert not collides(p20_fb, pos10_after), (p20_fb, pos10_after)

            # Second scratchpad-hide still hides only 20 while ordinary floats stay on ws 1.
            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 9
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk._win(30)["is_focused"] is True

            # Restore and release 20 via scratchpad-toggle fallback, then scratchpad-hide becomes a no-op.
            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 1 and desk._win(20)["is_focused"] is True
            assert run_ctl(["scratchpad-toggle"], no_nirius_env).returncode == 0
            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 1 and desk._win(10)["workspace_id"] == 1

            # Case 11: float-hide hides/restores ONLY ordinary floats per workspace, preserving global scratchpad,
            # PiP, and other workspaces' floats, with de-overlap on restore.
            desk._win(20)["is_floating"] = True
            desk._win(20)["workspace_id"] = 1
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 20)
            assert run_ctl(["scratchpad-toggle"], env).returncode == 0
            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            assert desk.scratchpad_ids == [20] and desk._win(20)["workspace_id"] == 1
            sp20_pos = list(desk._win(20)["layout"]["tile_pos_in_workspace_view"])

            desk._win(11)["workspace_id"] = 9  # isolate ordinary floats 10 & 40 on ws 1
            desk.state["windows"].extend([
                make_win(50, ws=2, focused=False, floating=True, pos=[200.0, 200.0]),
                make_win(60, ws=2, focused=False, floating=False, pos=[0.0, 33.0]),
            ])
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 10)
            desk.niri_reqs.clear()
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {10: 1, 40: 1}, desk.parked_floats
            assert desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9
            assert desk._win(20)["workspace_id"] == 1 and desk._win(12)["workspace_id"] == 1 and desk._win(50)["workspace_id"] == 2
            assert desk._win(30)["is_focused"] is True

            # Switch to ws 2: hiding/restoring on ws 2 affects ONLY 50 and never leaks 10/40 onto ws 2.
            for ws in desk.state["workspaces"]:
                ws["is_focused"] = (ws["id"] == 2)
                ws["is_active"] = (ws["id"] == 2)
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 50)
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {10: 1, 40: 1, 50: 2}, desk.parked_floats
            assert desk._win(50)["workspace_id"] == 9 and desk._win(60)["is_focused"] is True
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk._win(50)["workspace_id"] == 2 and desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9

            # Switch back to ws 1 with parked 10 & 40 overlapping visible global scratchpad 20 -> restore de-overlaps.
            for ws in desk.state["workspaces"]:
                ws["is_focused"] = (ws["id"] == 1)
                ws["is_active"] = (ws["id"] == 1)
            desk._win(10)["layout"]["tile_pos_in_workspace_view"] = list(sp20_pos)
            desk._win(10)["restored_pos"] = list(sp20_pos)
            desk._win(40)["layout"]["tile_pos_in_workspace_view"] = list(sp20_pos)
            desk._win(40)["restored_pos"] = list(sp20_pos)
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 30)
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {}, desk.parked_floats
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk._win(20)["layout"]["tile_pos_in_workspace_view"] == sp20_pos
            p10_res = desk._win(10)["layout"]["tile_pos_in_workspace_view"]
            p40_res = desk._win(40)["layout"]["tile_pos_in_workspace_view"]
            assert not collides(p10_res, sp20_pos) and not collides(p40_res, sp20_pos) and not collides(p10_res, p40_res)

            # Case 12: Orphan recovery when home workspace 2 closes while 50 is parked.
            for ws in desk.state["workspaces"]:
                ws["is_focused"] = (ws["id"] == 2)
                ws["is_active"] = (ws["id"] == 2)
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 50)
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {50: 2}, desk.parked_floats

            desk.state["workspaces"] = [ws for ws in desk.state["workspaces"] if ws["id"] != 2]
            for ws in desk.state["workspaces"]:
                ws["is_focused"] = (ws["id"] == 1)
                ws["is_active"] = (ws["id"] == 1)
            desk._win(10)["is_floating"] = False
            desk._win(40)["is_floating"] = False
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {}, desk.parked_floats
            assert desk._win(50)["workspace_id"] == 1

            # Case 13: Fallback without niriusd supports per-workspace float-hide isolation and orphan recovery.
            desk._win(20)["is_floating"] = False
            desk._win(10)["is_floating"] = True
            desk._win(10)["workspace_id"] = 1
            desk._win(10)["layout"]["tile_pos_in_workspace_view"] = list(sp20_pos)
            desk._win(10)["restored_pos"] = list(sp20_pos)
            desk._win(40)["is_floating"] = True
            desk._win(40)["workspace_id"] = 1
            desk._win(40)["layout"]["tile_pos_in_workspace_view"] = list(sp20_pos)
            desk._win(40)["restored_pos"] = list(sp20_pos)
            desk._win(50)["workspace_id"] = 9
            desk.state["workspaces"].append({"id": 2, "idx": 2, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": False, "is_focused": False})

            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 10)
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9
            assert desk._win(30)["is_focused"] is True

            # Empty ws 2 does not steal ws 1's parked floats in fallback either.
            for ws in desk.state["workspaces"]:
                ws["is_focused"] = (ws["id"] == 2)
                ws["is_active"] = (ws["id"] == 2)
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9

            # Restoring on ws 1 brings back 10 & 40 and de-overlaps them.
            for ws in desk.state["workspaces"]:
                ws["is_focused"] = (ws["id"] == 1)
                ws["is_active"] = (ws["id"] == 1)
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert not collides(desk._win(10)["layout"]["tile_pos_in_workspace_view"], desk._win(40)["layout"]["tile_pos_in_workspace_view"])

            # Case 14: Partial RPC failure on an older niriusd (ListScratchpad succeeds, FloatPark/ListParkedFloats fail)
            # falls back cleanly to state.json instead of silently no-oping.
            desk._win(40)["is_floating"] = False
            for w in desk.state["windows"]:
                w["is_focused"] = (w["id"] == 10)
            desk.legacy_nirius = True
            desk.nirius_reqs.clear()
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk._win(10)["workspace_id"] == 9
            assert desk._win(30)["is_focused"] is True
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk._win(10)["workspace_id"] == 1
            assert desk._win(10)["is_focused"] is True
            desk.legacy_nirius = False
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
        float_hide_bind = extract_block(binds, r"^\s*Mod\+Shift\+I\b[^\{]*\{")
        scratchpad_toggle_bind = extract_block(binds, r"^\s*Mod\+Alt\+I\b[^\{]*\{")
        scratchpad_hide_bind = extract_block(binds, r"^\s*Mod\+Alt\+Shift\+I\b[^\{]*\{")
        assert re.search(r'niri-float-ctl"\s+"float"', float_bind), float_bind
        assert re.search(r'niri-float-ctl"\s+"float-hide"', float_hide_bind), float_hide_bind
        assert re.search(r'niri-float-ctl"\s+"scratchpad-toggle"', scratchpad_toggle_bind), scratchpad_toggle_bind
        assert re.search(r'niri-float-ctl"\s+"scratchpad-hide"', scratchpad_hide_bind), scratchpad_hide_bind

        niriusd_lines = [
            line for line in kdl.splitlines()
            if line.startswith("spawn-at-startup ") and line.rstrip().endswith('/niriusd"')
        ]
        assert len(niriusd_lines) == 1, niriusd_lines
        PY

        nirius scratchpad-toggle --help | grep -Fq -- '--id'
        nirius scratchpad-hide-all --help >/dev/null
        nirius float-park --help | grep -Fq -- '--home-ws-id'
        nirius float-restore --help | grep -Fq -- '--ws-id'
        nirius list-parked-floats --help >/dev/null

        python3 ${testNiriFloatCtlPy} ${lib.escapeShellArg (lib.getExe' torvaldsNiriFloatCtl "niri-float-ctl")} \
          | grep -Fqx "NIRI_FLOAT_CTL_TESTS_PASSED"

        touch "$out"
      '';
}
