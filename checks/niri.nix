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

        def reset(
            self,
            windows,
            workspaces=None,
            scratchpad_ids=None,
            hidden_scratchpad_ids=None,
            parked_floats=None,
            legacy_nirius=False,
        ):
            self.niri_reqs.clear()
            self.nirius_reqs.clear()
            self.scratchpad_ids = list(scratchpad_ids or [])
            self.hidden_scratchpad_ids = set(hidden_scratchpad_ids or ())
            self.parked_floats = dict(parked_floats or {})
            self.legacy_nirius = legacy_nirius
            self.state["workspaces"] = list(
                workspaces
                if workspaces is not None
                else [
                    {"id": 1, "idx": 1, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": True, "is_focused": True},
                    {"id": 2, "idx": 2, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": False, "is_focused": False},
                    {"id": 9, "idx": 9, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": False, "is_focused": False},
                ]
            )
            self.state["windows"] = list(windows)

        def focus_workspace(self, ws_id):
            for ws in self.state["workspaces"]:
                active = ws["id"] == ws_id
                ws["is_focused"] = active
                ws["is_active"] = active

        def focus_window(self, wid):
            for w in self.state["windows"]:
                w["is_focused"] = w["id"] == wid

        def pos(self, wid):
            return list(self._win(wid)["layout"]["tile_pos_in_workspace_view"])

        def set_pos(self, wid, pos):
            w = self._win(wid)
            w["layout"]["tile_pos_in_workspace_view"] = list(pos)
            w["restored_pos"] = list(pos)

        def niri_actions(self):
            return [r["Action"] for r in self.niri_reqs if isinstance(r, dict) and "Action" in r]

        def niri_action_names(self):
            return [list(a.keys())[0] for a in self.niri_actions()]

        def _focus_only(self, wid):
            for other in self.state["windows"]:
                other["is_focused"] = other["id"] == wid

        def _stash_all_parked(self, ensure_floating=False):
            all_parked = set(self.hidden_scratchpad_ids) | set(self.parked_floats.keys())
            for wid in all_parked:
                w = self._win(wid)
                if w is not None:
                    if ensure_floating:
                        w["is_floating"] = True
                    w["workspace_id"] = 9
                    if w.get("is_focused"):
                        w["is_focused"] = False
            return len(all_parked)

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
                                count = self._stash_all_parked(ensure_floating=True)
                                resp = {"Ok": f"Moved {count} scratchpad windows."}
                    elif cmd == "ScratchpadHideAll":
                        for wid in self.scratchpad_ids:
                            self.hidden_scratchpad_ids.add(wid)
                        count = self._stash_all_parked()
                        resp = {"Ok": f"Moved {count} scratchpad windows."}
                    elif cmd == "ScratchpadShowAll":
                        fws = self._focused_ws_id()
                        self.hidden_scratchpad_ids.clear()
                        for wid in self.scratchpad_ids:
                            w = self._win(wid)
                            if w is not None:
                                w["workspace_id"] = fws
                                self._focus_only(wid)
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
                        count = self._stash_all_parked(ensure_floating=True)
                        resp = {"Ok": f"Moved {count} scratchpad windows."}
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
                                self._focus_only(wid)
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


    def collides(p1, p2):
        return abs(p1[0] - p2[0]) < 36.0 and abs(p1[1] - p2[1]) < 36.0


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
        no_nirius_env = dict(env, NIRI_FLOAT_CTL_NIRIUS_SOCK=str(root / "missing.sock"))

        def reset_case(desk, windows, **kwargs):
            state_file.unlink(missing_ok=True)
            desk.reset(windows, **kwargs)

        def test_cli_usage(_desk):
            res_help = run_ctl(["--help"], env)
            assert res_help.returncode == 0, res_help.stderr
            assert run_ctl([], env).returncode == 2
            assert run_ctl(["--bogus"], env).returncode == 2

        def test_first_float_applies_default_geometry_without_nirius(desk):
            reset_case(desk, [
                make_win(10, focused=True, floating=False),
                make_win(30, focused=False, floating=False, pos=[0.0, 33.0]),
            ])
            res = run_ctl(["float"], env)
            assert res.returncode == 0, res.stderr
            assert desk.niri_actions() == [
                {"MoveWindowToFloating": {"id": 10}},
                {"SetWindowWidth": {"id": 10, "change": {"SetProportion": 60.0}}},
                {"SetWindowHeight": {"id": 10, "change": {"SetProportion": 70.0}}},
                {"MoveFloatingWindow": {"id": 10, "x": {"SetProportion": 20.0}, "y": {"SetProportion": 15.0}}},
            ], desk.niri_actions()
            assert desk.nirius_reqs == []
            assert desk.scratchpad_ids == []

        def test_second_float_cascades_past_peer_and_ignores_pip(desk):
            base = [384.0, 190.05]
            reset_case(desk, [
                make_win(10, focused=False, floating=True, pos=base),
                make_win(99, app_id="zen", title="Picture-in-Picture", floating=True, pos=[base[0] + 44.0, base[1] + 44.0]),
                make_win(11, focused=True, floating=False),
            ])
            res = run_ctl(["float"], env)
            assert res.returncode == 0, res.stderr
            pos11 = desk.pos(11)
            assert abs(pos11[0] - (base[0] + 44.0)) < 1.0 and abs(pos11[1] - (base[1] + 44.0)) < 1.0, (base, pos11)
            assert desk.nirius_reqs == []
            assert desk.scratchpad_ids == []

        def test_refloat_preserves_size_and_dodges_collision(desk):
            peer_pos = [428.0, 234.05]
            reset_case(desk, [
                make_win(10, focused=True, floating=False),
                make_win(11, focused=False, floating=True, pos=peer_pos),
            ])
            assert run_ctl(["float"], env).returncode == 0

            w10 = desk._win(10)
            w10["is_floating"] = False
            w10["restored_pos"] = list(peer_pos)
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()

            res = run_ctl(["float"], env)
            assert res.returncode == 0, res.stderr
            acts = desk.niri_action_names()
            assert "SetWindowWidth" not in acts and "SetWindowHeight" not in acts, acts
            assert "MoveFloatingWindow" in acts, acts
            assert not collides(desk.pos(10), peer_pos), (desk.pos(10), peer_pos)
            assert desk.nirius_reqs == []

        def test_pip_float_and_scratchpad_toggle_ignored(desk):
            reset_case(desk, [
                make_win(12, app_id="zen", title="화면 속 화면", focused=True, floating=False),
            ])
            res_float = run_ctl(["float"], env)
            assert res_float.returncode == 0, res_float.stderr
            assert desk.niri_action_names() == ["MoveWindowToFloating"]
            assert desk.nirius_reqs == []

            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res_sp = run_ctl(["scratchpad-toggle"], env)
            assert res_sp.returncode == 0, res_sp.stderr
            assert desk.niri_actions() == []
            assert desk.nirius_reqs == []
            assert 12 not in desk.scratchpad_ids

        def test_scratchpad_hide_noop_leaves_ordinary_floats_untouched(desk):
            reset_case(desk, [
                make_win(10, focused=False, floating=True, pos=[300.0, 150.0]),
                make_win(20, app_id="zen", title="Little Zen", focused=False, floating=True, pos=[100.0, 100.0]),
                make_win(30, focused=True, floating=False, pos=[0.0, 33.0]),
            ])
            res = run_ctl(["scratchpad-hide"], env)
            assert res.returncode == 0, res.stderr
            assert desk.scratchpad_ids == []
            assert desk.nirius_reqs == ["ListScratchpad"]
            assert desk._win(10)["workspace_id"] == 1 and desk._win(20)["workspace_id"] == 1

        def test_scratchpad_toggle_enrolls_stashes_and_preserves_visible_scratchpad(desk):
            reset_case(desk, [
                make_win(10, floating=True, pos=[300.0, 150.0]),
                make_win(20, app_id="zen", title="Little Zen", floating=True, pos=[100.0, 100.0]),
                make_win(30, floating=False, pos=[0.0, 33.0]),
                make_win(40, focused=True, floating=False, pos=[0.0, 33.0]),
            ])
            res_a = run_ctl(["scratchpad-toggle"], env)
            assert res_a.returncode == 0, res_a.stderr
            assert desk.scratchpad_ids == [40]
            assert desk._win(40)["is_floating"] is True and desk._win(40)["workspace_id"] == 9
            assert desk._win(30)["is_focused"] is True
            acts_a = desk.niri_action_names()
            assert "SetWindowWidth" in acts_a and "SetWindowHeight" in acts_a and "FocusTiling" in acts_a, acts_a
            toggles_a = [c["ScratchpadToggle"] for c in desk.nirius_reqs if isinstance(c, dict) and "ScratchpadToggle" in c]
            assert toggles_a and toggles_a[0]["id"] == 40 and toggles_a[0]["no_move"] is False
            assert desk._win(10)["workspace_id"] == 1 and desk._win(20)["workspace_id"] == 1

            # Summon 40 onto ws 1, then enroll ordinary float 20: only 20 is stashed.
            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            assert desk._win(40)["workspace_id"] == 1
            desk.focus_window(20)
            desk.niri_reqs.clear()
            desk.nirius_reqs.clear()
            res_b = run_ctl(["scratchpad-toggle"], env)
            assert res_b.returncode == 0, res_b.stderr
            assert desk.scratchpad_ids == [40, 20]
            assert desk._win(20)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 1
            assert desk._win(10)["workspace_id"] == 1 and desk._win(30)["is_focused"] is True

        def test_scratchpad_hide_cycles_deoverlaps_and_focuses_tiling(desk):
            pos10 = [300.0, 150.0]
            pos11 = [428.0, 234.05]
            reset_case(
                desk,
                [
                    make_win(10, floating=True, pos=pos10),
                    make_win(11, floating=True, pos=pos11),
                    make_win(12, app_id="zen", title="화면 속 화면", floating=True, pos=[1500.0, 700.0]),
                    make_win(20, ws=9, app_id="zen", title="Little Zen", floating=True, pos=pos10),
                    make_win(30, focused=True, floating=False, pos=[0.0, 33.0]),
                    make_win(40, ws=1, floating=True, pos=pos10),
                ],
                scratchpad_ids=[40, 20],
                hidden_scratchpad_ids={20},
            )
            res_hide = run_ctl(["scratchpad-hide"], env)
            assert res_hide.returncode == 0, res_hide.stderr
            assert desk._win(40)["workspace_id"] == 9 and desk._win(20)["workspace_id"] == 9
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1 and desk._win(12)["workspace_id"] == 1
            assert "FocusTiling" not in desk.niri_action_names()

            desk.set_pos(20, pos10)
            desk.set_pos(40, pos10)
            res_show = run_ctl(["scratchpad-hide"], env)
            assert res_show.returncode == 0, res_show.stderr
            assert desk._win(20)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk.pos(10) == pos10 and desk.pos(11) == pos11
            p20, p40 = desk.pos(20), desk.pos(40)
            for sp_pos in (p20, p40):
                assert not collides(sp_pos, pos10) and not collides(sp_pos, pos11)
            assert not collides(p20, p40)

            desk.focus_window(40)
            desk.niri_reqs.clear()
            res_refocus = run_ctl(["scratchpad-hide"], env)
            assert res_refocus.returncode == 0, res_refocus.stderr
            assert "FocusTiling" in desk.niri_action_names()
            assert desk._win(30)["is_focused"] is True
            assert desk._win(10)["workspace_id"] == 1 and desk._win(11)["workspace_id"] == 1

        def test_scratchpad_toggle_releases_visible_scratchpad(desk):
            reset_case(
                desk,
                [
                    make_win(10, floating=True, pos=[300.0, 150.0]),
                    make_win(20, floating=True, pos=[200.0, 120.0]),
                    make_win(30, floating=False, pos=[0.0, 33.0]),
                    make_win(40, focused=True, floating=True, pos=[420.0, 220.0]),
                ],
                scratchpad_ids=[20, 40],
            )
            res = run_ctl(["scratchpad-toggle"], env)
            assert res.returncode == 0, res.stderr
            assert desk.scratchpad_ids == [20]
            assert desk._win(40)["workspace_id"] == 1 and desk._win(40)["is_focused"] is True
            assert "FocusTiling" not in desk.niri_action_names()
            toggles = [c["ScratchpadToggle"] for c in desk.nirius_reqs if isinstance(c, dict) and "ScratchpadToggle" in c]
            assert any(t["id"] == 40 and t["no_move"] is True for t in toggles)

            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            assert desk._win(20)["workspace_id"] == 9
            assert desk._win(40)["workspace_id"] == 1 and desk._win(10)["workspace_id"] == 1

        def test_scratchpad_hide_prunes_retiled_scratchpad_window(desk):
            reset_case(
                desk,
                [
                    make_win(20, floating=False, pos=[0.0, 33.0]),
                    make_win(30, focused=True, floating=False, pos=[0.0, 33.0]),
                ],
                scratchpad_ids=[20],
            )
            assert run_ctl(["scratchpad-hide"], env).returncode == 0
            assert desk.scratchpad_ids == []
            assert "ScratchpadShowAll" not in desk.nirius_reqs

        def test_scratchpad_fallback_without_niriusd(desk):
            overlap = [300.0, 150.0]
            reset_case(desk, [
                make_win(10, floating=True, pos=overlap),
                make_win(20, focused=True, floating=True, pos=overlap),
                make_win(30, floating=False, pos=[0.0, 33.0]),
                make_win(40, floating=True, pos=[500.0, 260.0]),
            ])
            assert run_ctl(["scratchpad-toggle"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 9
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk._win(30)["is_focused"] is True

            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 1 and desk._win(20)["is_focused"] is True
            assert not collides(desk.pos(20), overlap)

            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 9
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk._win(30)["is_focused"] is True

            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 1 and desk._win(20)["is_focused"] is True
            assert run_ctl(["scratchpad-toggle"], no_nirius_env).returncode == 0
            assert run_ctl(["scratchpad-hide"], no_nirius_env).returncode == 0
            assert desk._win(20)["workspace_id"] == 1 and desk._win(10)["workspace_id"] == 1

        def test_float_hide_per_workspace_isolation_and_deoverlap(desk):
            sp20_pos = [180.0, 180.0]
            reset_case(
                desk,
                [
                    make_win(10, ws=1, focused=True, floating=True, pos=sp20_pos),
                    make_win(12, ws=1, app_id="zen", title="화면 속 화면", floating=True, pos=[1500.0, 700.0]),
                    make_win(20, ws=1, app_id="zen", title="Little Zen", floating=True, pos=sp20_pos),
                    make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
                    make_win(40, ws=1, floating=True, pos=sp20_pos),
                    make_win(50, ws=2, floating=True, pos=[200.0, 200.0]),
                    make_win(60, ws=2, floating=False, pos=[0.0, 33.0]),
                ],
                scratchpad_ids=[20],
            )
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {10: 1, 40: 1}
            assert desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9
            assert desk._win(20)["workspace_id"] == 1 and desk._win(12)["workspace_id"] == 1 and desk._win(50)["workspace_id"] == 2
            assert desk._win(30)["is_focused"] is True

            # Switching to ws 2 parks/restores ONLY ws 2's float 50 and never leaks 10/40.
            desk.focus_workspace(2)
            desk.focus_window(50)
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {10: 1, 40: 1, 50: 2}
            assert desk._win(50)["workspace_id"] == 9 and desk._win(60)["is_focused"] is True
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk._win(50)["workspace_id"] == 2 and desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9

            # Restoring ws 1 de-overlaps 10 & 40 away from visible global scratchpad 20 and each other.
            desk.focus_workspace(1)
            desk.set_pos(10, sp20_pos)
            desk.set_pos(40, sp20_pos)
            desk.focus_window(30)
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {}
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert desk.pos(20) == sp20_pos
            p10, p40 = desk.pos(10), desk.pos(40)
            assert not collides(p10, sp20_pos) and not collides(p40, sp20_pos) and not collides(p10, p40)

        def test_float_hide_recovers_orphaned_parked_floats(desk):
            reset_case(desk, [
                make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
                make_win(50, ws=2, focused=True, floating=True, pos=[200.0, 200.0]),
                make_win(60, ws=2, floating=False, pos=[0.0, 33.0]),
            ])
            desk.focus_workspace(2)
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {50: 2}

            desk.state["workspaces"] = [ws for ws in desk.state["workspaces"] if ws["id"] != 2]
            desk.focus_workspace(1)
            desk.focus_window(30)
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk.parked_floats == {}
            assert desk._win(50)["workspace_id"] == 1

        def test_float_hide_fallback_without_niriusd(desk):
            overlap = [180.0, 180.0]
            reset_case(desk, [
                make_win(10, ws=1, focused=True, floating=True, pos=overlap),
                make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
                make_win(40, ws=1, floating=True, pos=overlap),
                make_win(60, ws=2, floating=False, pos=[0.0, 33.0]),
            ])
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9
            assert desk._win(30)["is_focused"] is True

            # A workspace with no visible or parked floats does not steal ws 1's parked floats.
            desk.focus_workspace(2)
            desk.focus_window(60)
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 9 and desk._win(40)["workspace_id"] == 9

            # Restoring ws 1 brings back 10 & 40 and de-overlaps them.
            desk.focus_workspace(1)
            desk.focus_window(30)
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(10)["workspace_id"] == 1 and desk._win(40)["workspace_id"] == 1
            assert not collides(desk.pos(10), desk.pos(40))

            # Parking float 50 on ws 2 then closing ws 2 recovers 50 as an orphan onto ws 1.
            desk.state["windows"].append(make_win(50, ws=2, floating=True, pos=[260.0, 260.0]))
            desk.focus_workspace(2)
            desk.focus_window(50)
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(50)["workspace_id"] == 9 and desk._win(60)["is_focused"] is True

            desk.state["workspaces"] = [ws for ws in desk.state["workspaces"] if ws["id"] != 2]
            desk.focus_workspace(1)
            desk._win(10)["is_floating"] = False
            desk._win(40)["is_floating"] = False
            assert run_ctl(["float-hide"], no_nirius_env).returncode == 0
            assert desk._win(50)["workspace_id"] == 1

        def test_float_hide_falls_back_on_legacy_niriusd(desk):
            reset_case(
                desk,
                [
                    make_win(10, ws=1, focused=True, floating=True, pos=[180.0, 180.0]),
                    make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
                ],
                legacy_nirius=True,
            )
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk._win(10)["workspace_id"] == 9 and desk._win(30)["is_focused"] is True
            assert run_ctl(["float-hide"], env).returncode == 0
            assert desk._win(10)["workspace_id"] == 1 and desk._win(10)["is_focused"] is True

        desk = MockDesktop(niri_sock, nirius_sock)
        try:
            for test_fn in (
                test_cli_usage,
                test_first_float_applies_default_geometry_without_nirius,
                test_second_float_cascades_past_peer_and_ignores_pip,
                test_refloat_preserves_size_and_dodges_collision,
                test_pip_float_and_scratchpad_toggle_ignored,
                test_scratchpad_hide_noop_leaves_ordinary_floats_untouched,
                test_scratchpad_toggle_enrolls_stashes_and_preserves_visible_scratchpad,
                test_scratchpad_hide_cycles_deoverlaps_and_focuses_tiling,
                test_scratchpad_toggle_releases_visible_scratchpad,
                test_scratchpad_hide_prunes_retiled_scratchpad_window,
                test_scratchpad_fallback_without_niriusd,
                test_float_hide_per_workspace_isolation_and_deoverlap,
                test_float_hide_recovers_orphaned_parked_floats,
                test_float_hide_fallback_without_niriusd,
                test_float_hide_falls_back_on_legacy_niriusd,
            ):
                test_fn(desk)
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
