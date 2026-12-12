import fcntl
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import threading
import unittest

BIN_PATH = sys.argv[1]


def run_ctl(args, env, *, timeout=10):
    return subprocess.run(
        [BIN_PATH, *args],
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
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
        self.fail_rpc = False
        self.fail_list_rpc = False
        self.niri_focused_window_override = None
        self.niri_drop_on_request = None
        self.niri_override = None
        self.list_override = None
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
        self.lock = threading.Lock()
        self.thread_errors = []
        self.stop = threading.Event()
        self._niri_srv = self._bind(self.niri_sock)
        try:
            self._nirius_srv = self._bind(self.nirius_sock)
        except Exception:
            self._niri_srv.close()
            raise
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
        if self.thread_errors:
            raise AssertionError(f"MockDesktop server thread failed: {self.thread_errors!r}")

    def reset(
        self,
        windows,
        workspaces=None,
        scratchpad_ids=None,
        hidden_scratchpad_ids=None,
        parked_floats=None,
        fail_rpc=False,
        fail_list_rpc=False,
    ):
        self.niri_reqs.clear()
        self.nirius_reqs.clear()
        self.scratchpad_ids = list(scratchpad_ids or [])
        self.hidden_scratchpad_ids = set(hidden_scratchpad_ids or ())
        self.parked_floats = dict(parked_floats or {})
        self.fail_rpc = fail_rpc
        self.fail_list_rpc = fail_list_rpc
        self.niri_focused_window_override = None
        self.niri_drop_on_request = None
        self.niri_override = None
        self.list_override = None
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

    def size(self, wid):
        return list(self._win(wid)["layout"]["window_size"])

    def set_size(self, wid, size):
        layout = self._win(wid)["layout"]
        layout["window_size"] = list(size)
        layout["tile_size"] = list(size)

    def set_pos(self, wid, pos):
        w = self._win(wid)
        w["layout"]["tile_pos_in_workspace_view"] = list(pos)
        w["restored_pos"] = list(pos)

    def workspace_of(self, wid):
        return self._win(wid)["workspace_id"]

    def is_focused(self, wid):
        return bool(self._win(wid)["is_focused"])

    def is_floating(self, wid):
        return bool(self._win(wid)["is_floating"])

    def set_floating(self, wid, floating, *, restored_pos=None):
        w = self._win(wid)
        w["is_floating"] = floating
        if restored_pos is not None:
            w["restored_pos"] = list(restored_pos)

    def remove_workspace(self, ws_id):
        self.state["workspaces"] = [ws for ws in self.state["workspaces"] if ws["id"] != ws_id]

    def niri_actions(self):
        return [r["Action"] for r in self.niri_reqs if isinstance(r, dict) and "Action" in r]

    def niri_action_names(self):
        return [list(a.keys())[0] for a in self.niri_actions()]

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
        if self.niri_override:
            key = req if isinstance(req, str) else next(iter(req["Action"]))
            override = self.niri_override(key)
            if override is not None:
                return override
        if req == "FocusedWindow":
            if self.niri_focused_window_override is not None:
                return self.niri_focused_window_override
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
                        elif "AdjustFixed" in chg:
                            cur[axis_idx] += float(chg["AdjustFixed"])
                    w["layout"]["tile_pos_in_workspace_view"] = cur
                    w["restored_pos"] = list(cur)
            elif "SetWindowWidth" in act or "SetWindowHeight" in act:
                if "SetWindowWidth" in act:
                    resize, axis, span = act["SetWindowWidth"], 0, self.state["output_w"]
                else:
                    resize, axis = act["SetWindowHeight"], 1
                    span = self.state["output_h"] - self.state["bar_h"]
                wid = resize["id"]
                size = self.size(wid)
                change = resize["change"]
                if "SetProportion" in change:
                    size[axis] = round(span * change["SetProportion"] / 100)
                elif "SetFixed" in change:
                    size[axis] = change["SetFixed"]
                else:
                    return {"Err": f"unexpected resize: {change!r}"}
                self.set_size(wid, size)
            elif "MoveWindowToWorkspace" in act:
                mv = act["MoveWindowToWorkspace"]
                w = self._win(mv.get("window_id"))
                if w is not None:
                    w["workspace_id"] = mv["reference"]["Id"]
                    if not mv.get("focus", True) and w.get("is_focused"):
                        w["is_focused"] = False
                    elif mv.get("focus", False):
                        self.focus_window(w["id"])
            elif "FocusTiling" in act:
                fws = self._focused_ws_id()
                for w in self.state["windows"]:
                    w["is_focused"] = False
                for w in self.state["windows"]:
                    if w["workspace_id"] == fws and not w["is_floating"]:
                        w["is_focused"] = True
                        break
            else:
                return {"Err": f"unexpected action: {act!r}"}
            return {"Ok": "Handled"}
        return {"Err": f"unexpected request: {req!r}"}

    def _handle_nirius_cmd(self, cmd):
        self.nirius_reqs.append(cmd)
        if cmd == "ListScratchpad":
            if self.list_override is not None:
                return self.list_override
            if self.fail_list_rpc:
                return {"Err": "simulated nirius list rpc failure"}
            text = "\n".join(
                f'id: {i}, app-id: Some("app"), title: Some("t"), on workspace: Some(1)'
                for i in self.scratchpad_ids
            )
            return {"Ok": text}
        if isinstance(cmd, dict) and "ScratchpadRemove" in cmd:
            wid = cmd["ScratchpadRemove"].get("id")
            if wid in self.scratchpad_ids:
                self.scratchpad_ids.remove(wid)
            self.hidden_scratchpad_ids.discard(wid)
            self.parked_floats.pop(wid, None)
            return {"Ok": f"Removed window {wid} from scratchpad."}
        if self.fail_rpc:
            return {"Err": "simulated nirius rpc failure"}
        if isinstance(cmd, dict) and "ScratchpadToggle" in cmd:
            wid = cmd["ScratchpadToggle"].get("id")
            no_move = cmd["ScratchpadToggle"].get("no_move", False)
            self.parked_floats.pop(wid, None)
            if wid in self.scratchpad_ids:
                self.scratchpad_ids.remove(wid)
                self.hidden_scratchpad_ids.discard(wid)
                return {"Ok": f"Removed window {wid} from scratchpad."}
            self.scratchpad_ids.append(wid)
            if no_move:
                self.hidden_scratchpad_ids.discard(wid)
                return {"Ok": f"Added window {wid} to scratchpad (no move)."}
            self.hidden_scratchpad_ids.add(wid)
            count = self._stash_all_parked(ensure_floating=True)
            return {"Ok": f"Moved {count} scratchpad windows."}
        if cmd == "ScratchpadHideAll":
            for wid in self.scratchpad_ids:
                self.hidden_scratchpad_ids.add(wid)
            count = self._stash_all_parked()
            return {"Ok": f"Moved {count} scratchpad windows."}
        if cmd == "ScratchpadShowAll":
            fws = self._focused_ws_id()
            self.hidden_scratchpad_ids.clear()
            for wid in self.scratchpad_ids:
                w = self._win(wid)
                if w is not None:
                    w["workspace_id"] = fws
                    self.focus_window(wid)
            return {"Ok": f"Moved {len(self.scratchpad_ids)} scratchpad windows."}
        if isinstance(cmd, dict) and "FloatPark" in cmd:
            fp = cmd["FloatPark"]
            home_ws = fp["home_ws_id"]
            for wid in fp["ids"]:
                if wid not in self.scratchpad_ids:
                    self.parked_floats[wid] = home_ws
            count = self._stash_all_parked(ensure_floating=True)
            return {"Ok": f"Moved {count} scratchpad windows."}
        if isinstance(cmd, dict) and "FloatRestore" in cmd:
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
                    self.focus_window(wid)
            return {"Ok": f"Restored {len(to_restore)} parked floating windows."}
        return {"Err": f"unexpected nirius cmd: {cmd!r}"}

    def _serve_niri(self):
        try:
            while not self.stop.is_set():
                try:
                    conn, _ = self._niri_srv.accept()
                except TimeoutError:
                    continue
                except OSError:
                    break
                with conn:
                    conn.settimeout(2.0)
                    with conn.makefile("r", encoding="utf-8") as reader:
                        for line in reader:
                            line = line.strip()
                            if not line:
                                continue
                            with self.lock:
                                parsed_req = json.loads(line)
                                if self.niri_drop_on_request is not None and self.niri_drop_on_request(parsed_req):
                                    self.niri_reqs.append(parsed_req)
                                    break
                                resp = self._handle_niri_req(parsed_req)
                            conn.sendall((json.dumps(resp) + "\n").encode("utf-8"))
        except BaseException as exc:
            self.thread_errors.append(exc)

    def _serve_nirius(self):
        try:
            while not self.stop.is_set():
                try:
                    conn, _ = self._nirius_srv.accept()
                except TimeoutError:
                    continue
                except OSError:
                    break
                with conn:
                    conn.settimeout(2.0)
                    chunks = []
                    while True:
                        buf = conn.recv(4096)
                        if not buf:
                            break
                        chunks.append(buf)
                    raw = b"".join(chunks).decode("utf-8").strip()
                    if not raw:
                        continue
                    with self.lock:
                        resp = self._handle_nirius_cmd(json.loads(raw))
                    conn.sendall(json.dumps(resp).encode("utf-8"))
        except BaseException as exc:
            self.thread_errors.append(exc)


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


class NiriFloatCtlTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmpdir = tempfile.TemporaryDirectory()
        root = pathlib.Path(cls._tmpdir.name)
        niri_sock = root / "niri.sock"
        nirius_sock = root / "nirius.sock"
        cls.state_file = root / "state.json"
        cls.env = dict(
            os.environ,
            NIRI_SOCKET=str(niri_sock),
            NIRI_FLOAT_CTL_NIRIUS_SOCK=str(nirius_sock),
            NIRI_FLOAT_CTL_STATE=str(cls.state_file),
        )
        cls.no_nirius_env = dict(cls.env, NIRI_FLOAT_CTL_NIRIUS_SOCK=str(root / "missing.sock"))
        cls.desk = MockDesktop(niri_sock, nirius_sock)

    @classmethod
    def tearDownClass(cls):
        cls.desk.close()
        cls._tmpdir.cleanup()

    def reset_case(self, windows, **kwargs):
        self.state_file.unlink(missing_ok=True)
        self.desk.reset(windows, **kwargs)

    def test_cli_usage(self):
        res_help = run_ctl(["--help"], self.env)
        self.assertEqual(res_help.returncode, 0, res_help.stderr)
        self.assertEqual(run_ctl([], self.env).returncode, 2)
        self.assertEqual(run_ctl(["--bogus"], self.env).returncode, 2)

    def assert_default_geometry(self, wid):
        self.assertTrue(self.desk.is_floating(wid))
        width = self.desk.state["output_w"]
        top = self.desk.state["bar_h"]
        height = self.desk.state["output_h"] - top
        w, h = self.desk.size(wid)
        x, y = self.desk.pos(wid)
        self.assertAlmostEqual(w, width * 0.60, delta=1)
        self.assertAlmostEqual(h, height * 0.70, delta=1)
        self.assertAlmostEqual(x + w / 2, width / 2, delta=1)
        self.assertAlmostEqual(y + h / 2, top + height / 2, delta=1)

    def test_first_float_applies_default_geometry_without_nirius_enrollment(self):
        self.reset_case([make_win(10, focused=True, floating=False)])
        res = run_ctl(["float"], self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assert_default_geometry(10)
        self.assertEqual(self.desk.scratchpad_ids, [])
        self.assertEqual(self.desk.parked_floats, {})

    def test_second_float_cascades_past_peer_and_ignores_pip(self):
        base = [384.0, 190.05]

        def placement(*extra):
            self.reset_case([
                make_win(10, floating=True, pos=base),
                *extra,
                make_win(11, focused=True),
            ])
            res = run_ctl(["float"], self.env)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertTrue(self.desk.is_floating(11))
            self.assertFalse(collides(self.desk.pos(11), base))
            return self.desk.pos(11)

        without_pip = placement()
        pip = make_win(99, app_id="zen", title="Picture-in-Picture", floating=True, pos=without_pip)
        self.assertEqual(placement(pip), without_pip)

    def test_refloat_preserves_size_and_dodges_collision(self):
        peer_pos = [428.0, 234.05]
        self.reset_case([
            make_win(10, focused=True, floating=False),
            make_win(11, focused=False, floating=True, pos=peer_pos),
        ])
        self.assertEqual(run_ctl(["float"], self.env).returncode, 0)

        self.desk.set_size(10, [800, 500])
        self.desk.set_floating(10, False, restored_pos=peer_pos)

        res = run_ctl(["float"], self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(self.desk.is_floating(10))
        self.assertEqual(self.desk.size(10), [800, 500])
        self.assertFalse(collides(self.desk.pos(10), peer_pos))

    def test_pip_float_and_scratchpad_toggle_ignored(self):
        pos = [1500.0, 700.0]
        self.reset_case([make_win(12, app_id="zen", title="화면 속 화면", focused=True, pos=pos)])
        self.desk.set_size(12, [360, 240])
        res_float = run_ctl(["float"], self.env)
        self.assertEqual(res_float.returncode, 0, res_float.stderr)
        self.assertTrue(self.desk.is_floating(12))
        self.assertEqual(self.desk.pos(12), pos)
        self.assertEqual(self.desk.size(12), [360, 240])

        res_sp = run_ctl(["scratchpad-toggle"], self.env)
        self.assertEqual(res_sp.returncode, 0, res_sp.stderr)
        self.assertEqual(self.desk.scratchpad_ids, [])
        self.assertEqual(self.desk.parked_floats, {})
        self.assertEqual(self.desk.workspace_of(12), 1)
        self.assertTrue(self.desk.is_focused(12))

    def test_scratchpad_hide_noop_leaves_ordinary_floats_untouched(self):
        self.reset_case([
            make_win(10, focused=False, floating=True, pos=[300.0, 150.0]),
            make_win(20, app_id="zen", title="Little Zen", focused=False, floating=True, pos=[100.0, 100.0]),
            make_win(30, focused=True, floating=False, pos=[0.0, 33.0]),
        ])
        res = run_ctl(["scratchpad-hide"], self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self.desk.scratchpad_ids, [])
        self.assertEqual(self.desk.niri_actions(), [])
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(20), 1)

    def test_scratchpad_toggle_enrolls_tiled_and_floating_windows(self):
        self.reset_case([
            make_win(10, floating=True, pos=[300.0, 150.0]),
            make_win(20, app_id="zen", title="Little Zen", floating=True, pos=[100.0, 100.0]),
            make_win(30, floating=False, pos=[0.0, 33.0]),
            make_win(40, focused=True, floating=False, pos=[0.0, 33.0]),
        ])
        res_a = run_ctl(["scratchpad-toggle"], self.env)
        self.assertEqual(res_a.returncode, 0, res_a.stderr)
        self.assertEqual(self.desk.scratchpad_ids, [40])
        self.assert_default_geometry(40)
        self.assertEqual(self.desk.workspace_of(40), 9)
        self.assertTrue(self.desk.is_focused(30))
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(20), 1)

        self.desk.focus_window(20)
        original_size = self.desk.size(20)
        original_pos = self.desk.pos(20)
        res_b = run_ctl(["scratchpad-toggle"], self.env)
        self.assertEqual(res_b.returncode, 0, res_b.stderr)
        self.assertEqual(self.desk.size(20), original_size)
        self.assertEqual(self.desk.pos(20), original_pos)
        self.assertEqual(self.desk.scratchpad_ids, [40, 20])
        self.assertEqual(self.desk.workspace_of(20), 9)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertTrue(self.desk.is_focused(30))

    def test_scratchpad_hide_cycles_deoverlaps_and_focuses_tiling(self):
        pos10 = [300.0, 150.0]
        pos11 = [428.0, 234.05]
        self.reset_case(
            [
                make_win(10, focused=True, floating=True, pos=pos10),
                make_win(11, floating=True, pos=pos11),
                make_win(12, app_id="zen", title="화면 속 화면", floating=True, pos=[1500.0, 700.0]),
                make_win(20, ws=9, app_id="zen", title="Little Zen", floating=True, pos=pos10),
                make_win(30, floating=False, pos=[0.0, 33.0]),
                make_win(40, ws=1, floating=True, pos=pos10),
            ],
            scratchpad_ids=[40, 20],
            hidden_scratchpad_ids={20},
        )
        res_hide = run_ctl(["scratchpad-hide"], self.env)
        self.assertEqual(res_hide.returncode, 0, res_hide.stderr)
        self.assertEqual(self.desk.workspace_of(40), 9)
        self.assertEqual(self.desk.workspace_of(20), 9)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(11), 1)
        self.assertEqual(self.desk.workspace_of(12), 1)
        self.assertTrue(self.desk.is_focused(10))

        self.desk.set_pos(20, pos10)
        self.desk.set_pos(40, pos10)
        res_show = run_ctl(["scratchpad-hide"], self.env)
        self.assertEqual(res_show.returncode, 0, res_show.stderr)
        self.assertEqual(self.desk.workspace_of(20), 1)
        self.assertEqual(self.desk.workspace_of(40), 1)
        self.assertEqual(self.desk.pos(10), pos10)
        self.assertEqual(self.desk.pos(11), pos11)
        p20, p40 = self.desk.pos(20), self.desk.pos(40)
        for sp_pos in (p20, p40):
            self.assertFalse(collides(sp_pos, pos10))
            self.assertFalse(collides(sp_pos, pos11))
        self.assertFalse(collides(p20, p40))

        self.desk.focus_window(40)
        res_refocus = run_ctl(["scratchpad-hide"], self.env)
        self.assertEqual(res_refocus.returncode, 0, res_refocus.stderr)
        self.assertTrue(self.desk.is_focused(30))

    def test_scratchpad_toggle_releases_visible_scratchpad(self):
        self.reset_case(
            [
                make_win(10, floating=True, pos=[300.0, 150.0]),
                make_win(20, floating=True, pos=[200.0, 120.0]),
                make_win(30, floating=False, pos=[0.0, 33.0]),
                make_win(40, focused=True, floating=True, pos=[420.0, 220.0]),
            ],
            scratchpad_ids=[20, 40],
        )
        res = run_ctl(["scratchpad-toggle"], self.env)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self.desk.scratchpad_ids, [20])
        self.assertEqual(self.desk.workspace_of(40), 1)
        self.assertTrue(self.desk.is_focused(40))

        self.assertEqual(run_ctl(["scratchpad-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(20), 9)
        self.assertEqual(self.desk.workspace_of(40), 1)
        self.assertEqual(self.desk.workspace_of(10), 1)

    def test_scratchpad_hide_prunes_retiled_scratchpad_window(self):
        self.reset_case(
            [
                make_win(20, ws=2, floating=False, pos=[0.0, 33.0]),
                make_win(30, ws=1, focused=True, floating=False, pos=[0.0, 33.0]),
            ],
            scratchpad_ids=[20],
        )
        self.assertEqual(run_ctl(["scratchpad-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.scratchpad_ids, [])
        self.assertIn({"ScratchpadRemove": {"id": 20}}, self.desk.nirius_reqs)
        self.assertFalse(
            any(isinstance(req, dict) and "ScratchpadToggle" in req for req in self.desk.nirius_reqs),
            self.desk.nirius_reqs,
        )
        self.assertEqual(self.desk.workspace_of(20), 2)
        self.assertTrue(self.desk.is_focused(30))

    def test_scratchpad_fallback_without_niriusd(self):
        overlap = [300.0, 150.0]
        self.reset_case([
            make_win(10, floating=True, pos=overlap),
            make_win(20, focused=True, floating=True, pos=overlap),
            make_win(30, floating=False, pos=[0.0, 33.0]),
            make_win(40, floating=True, pos=[500.0, 260.0]),
        ])
        self.assertEqual(run_ctl(["scratchpad-toggle"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(20), 9)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(40), 1)
        self.assertTrue(self.desk.is_focused(30))

        self.assertEqual(run_ctl(["scratchpad-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(20), 1)
        self.assertTrue(self.desk.is_focused(20))
        self.assertFalse(collides(self.desk.pos(20), overlap))

        self.assertEqual(run_ctl(["scratchpad-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(20), 9)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(40), 1)
        self.assertTrue(self.desk.is_focused(30))

        self.assertEqual(run_ctl(["scratchpad-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(20), 1)
        self.assertTrue(self.desk.is_focused(20))
        self.assertEqual(run_ctl(["scratchpad-toggle"], self.no_nirius_env).returncode, 0)
        self.assertEqual(run_ctl(["scratchpad-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(20), 1)
        self.assertEqual(self.desk.workspace_of(10), 1)

    def test_scratchpad_fallback_prunes_dead_ids_without_bottom_workspace(self):
        self.reset_case(
            [make_win(20, ws=1, floating=True, pos=[300.0, 150.0])],
            workspaces=[
                {"id": 1, "idx": 1, "name": None, "output": "eDP-1", "is_urgent": False, "is_active": True, "is_focused": True},
            ],
        )
        self.state_file.write_text(json.dumps({"floated_ids": [], "hidden_ids": [20, 999], "parked_floats": []}))
        self.assertEqual(run_ctl(["scratchpad-hide"], self.no_nirius_env).returncode, 0)
        saved = json.loads(self.state_file.read_text())
        self.assertEqual(saved["hidden_ids"], [20])

    def test_float_hide_per_workspace_isolation_and_deoverlap(self):
        sp20_pos = [180.0, 180.0]
        self.reset_case(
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
        self.assertEqual(run_ctl(["float-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.parked_floats, {10: 1, 40: 1})
        self.assertEqual(self.desk.workspace_of(10), 9)
        self.assertEqual(self.desk.workspace_of(40), 9)
        self.assertEqual(self.desk.workspace_of(20), 1)
        self.assertEqual(self.desk.workspace_of(12), 1)
        self.assertEqual(self.desk.workspace_of(50), 2)
        self.assertTrue(self.desk.is_focused(30))

        self.desk.focus_workspace(2)
        self.desk.focus_window(50)
        self.assertEqual(run_ctl(["float-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.parked_floats, {10: 1, 40: 1, 50: 2})
        self.assertEqual(self.desk.workspace_of(50), 9)
        self.assertTrue(self.desk.is_focused(60))
        self.assertEqual(run_ctl(["float-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(50), 2)
        self.assertEqual(self.desk.workspace_of(10), 9)
        self.assertEqual(self.desk.workspace_of(40), 9)

        self.desk.focus_workspace(1)
        self.desk.set_pos(10, sp20_pos)
        self.desk.set_pos(40, sp20_pos)
        self.desk.focus_window(30)
        self.assertEqual(run_ctl(["float-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.parked_floats, {})
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(40), 1)
        self.assertEqual(self.desk.pos(20), sp20_pos)
        p10, p40 = self.desk.pos(10), self.desk.pos(40)
        self.assertFalse(collides(p10, sp20_pos))
        self.assertFalse(collides(p40, sp20_pos))
        self.assertFalse(collides(p10, p40))

    def test_float_hide_fallback_without_niriusd(self):
        overlap = [180.0, 180.0]
        self.reset_case([
            make_win(10, ws=1, focused=True, floating=True, pos=overlap),
            make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
            make_win(40, ws=1, floating=True, pos=overlap),
            make_win(60, ws=2, floating=False, pos=[0.0, 33.0]),
        ])
        self.assertEqual(run_ctl(["float-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.state_file.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.desk.workspace_of(10), 9)
        self.assertEqual(self.desk.workspace_of(40), 9)
        self.assertTrue(self.desk.is_focused(30))

        self.desk.focus_workspace(2)
        self.desk.focus_window(60)
        self.assertEqual(run_ctl(["float-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(10), 9)
        self.assertEqual(self.desk.workspace_of(40), 9)

        self.desk.focus_workspace(1)
        self.desk.focus_window(30)
        self.assertEqual(run_ctl(["float-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(40), 1)
        self.assertFalse(collides(self.desk.pos(10), self.desk.pos(40)))

    def test_float_hide_fallback_restores_orphaned_parked_window(self):
        self.reset_case([
            make_win(30, ws=1, focused=False, floating=False, pos=[0.0, 33.0]),
            make_win(50, ws=2, focused=True, floating=True, pos=[260.0, 260.0]),
            make_win(60, ws=2, floating=False, pos=[0.0, 33.0]),
        ])
        self.desk.focus_workspace(2)
        self.assertEqual(run_ctl(["float-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(50), 9)
        self.assertTrue(self.desk.is_focused(60))

        self.desk.remove_workspace(2)
        self.desk.focus_workspace(1)
        self.desk.focus_window(30)
        self.assertEqual(run_ctl(["float-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(50), 1)

    def test_nirius_post_connect_rpc_error_does_not_split_brain_to_state(self):
        for fail_kwargs in ({"fail_rpc": True}, {"fail_list_rpc": True}):
            self.reset_case(
                [
                    make_win(10, ws=1, focused=True, floating=True, pos=[180.0, 180.0]),
                    make_win(20, ws=1, floating=True, pos=[220.0, 220.0]),
                    make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
                ],
                scratchpad_ids=[20],
                **fail_kwargs,
            )
            for cmd in (["float-hide"], ["scratchpad-hide"], ["scratchpad-toggle"]):
                res = run_ctl(cmd, self.env)
                self.assertEqual(res.returncode, 1, (fail_kwargs, cmd))
                if self.desk.fail_list_rpc:
                    self.assertFalse(self.state_file.exists(), (fail_kwargs, cmd))
                else:
                    saved = json.loads(self.state_file.read_text())
                    self.assertTrue(saved["nirius_owned"])
                    self.assertEqual(saved["hidden_ids"], [])
                    self.assertEqual(saved["parked_floats"], [])
                self.assertEqual(self.desk.workspace_of(10), 1, (fail_kwargs, cmd))
                self.assertEqual(self.desk.workspace_of(20), 1, (fail_kwargs, cmd))

    def test_unset_runtime_dir_skips_tmp_state_file(self):
        self.reset_case([make_win(10, focused=True, floating=False)])
        env = dict(self.env)
        env.pop("XDG_RUNTIME_DIR", None)
        env.pop("NIRI_FLOAT_CTL_NIRIUS_SOCK", None)
        env.pop("NIRI_FLOAT_CTL_STATE", None)
        tmp_state = pathlib.Path("/tmp/niri-float-ctl-state.json")
        if tmp_state.exists():
            self.skipTest("/tmp/niri-float-ctl-state.json already exists before test")
        res = run_ctl(["float"], env)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse(tmp_state.exists())

        for cmd in (["float-hide"], ["scratchpad-hide"], ["scratchpad-toggle"]):
            res_missing = run_ctl(cmd, env)
            self.assertEqual(res_missing.returncode, 1, cmd)
            self.assertIn("no local state path", res_missing.stderr, cmd)

    def test_corrupt_state_file_is_not_overwritten_by_fallback_commands(self):
        self.reset_case([
            make_win(10, ws=1, focused=True, floating=True, pos=[180.0, 180.0]),
            make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
        ])
        corrupt_text = "{not-valid-json"
        self.state_file.write_text(corrupt_text, encoding="utf-8")
        for cmd in (["float-hide"], ["scratchpad-hide"], ["scratchpad-toggle"]):
            res = run_ctl(cmd, self.no_nirius_env)
            self.assertEqual(res.returncode, 1, cmd)
            self.assertIn("corrupt state file", res.stderr, cmd)
            self.assertEqual(self.state_file.read_text(encoding="utf-8"), corrupt_text, cmd)
            self.assertEqual(self.desk.workspace_of(10), 1, cmd)

    def test_overlong_nirius_socket_override_fails_fast_without_fallback(self):
        self.reset_case([
            make_win(10, ws=1, focused=True, floating=True, pos=[180.0, 180.0]),
        ])
        env = dict(self.env, NIRI_FLOAT_CTL_NIRIUS_SOCK="/" + "a" * 200)
        res = run_ctl(["float-hide"], env)
        self.assertEqual(res.returncode, 1)
        self.assertIn("UNIX socket path limit", res.stderr)
        self.assertFalse(self.state_file.exists())
        self.assertEqual(self.desk.workspace_of(10), 1)

    def test_malformed_focused_window_payload_fails_post_float_query(self):
        for payload in ({"Ok": {}}, {"Ok": {"FocusedWindow": "not-an-object"}}):
            self.reset_case([make_win(10, focused=True)])
            self.desk.niri_focused_window_override = payload
            result = run_ctl(["float"], self.no_nirius_env)
            self.assertEqual(result.returncode, 1, payload)
            self.assertIn("invalid FocusedWindow payload", result.stderr, payload)

    def test_queued_commands_snapshot_only_after_lock_and_see_previous_move(self):
        self.reset_case([make_win(10, focused=True, floating=True)])
        with open(str(self.state_file) + ".lock", "a") as lock:
            fcntl.lockf(lock, fcntl.LOCK_EX)
            processes = [
                subprocess.Popen([BIN_PATH, "float-hide"], env=self.no_nirius_env, stderr=subprocess.PIPE)
                for _ in range(2)
            ]
            try:
                for process in processes:
                    with self.assertRaises(subprocess.TimeoutExpired):
                        process.wait(timeout=0.1)
                self.assertEqual(self.desk.niri_reqs, [])
                self.desk.reset([make_win(20, focused=True, floating=True)])
            finally:
                fcntl.lockf(lock, fcntl.LOCK_UN)
                for process in processes:
                    _, stderr = process.communicate(timeout=5)
                    self.assertEqual(process.returncode, 0, stderr)
        moves = [a["MoveWindowToWorkspace"] for a in self.desk.niri_actions() if "MoveWindowToWorkspace" in a]
        self.assertEqual([(m["window_id"], m["reference"]["Id"]) for m in moves], [(20, 9), (20, 1)])
        self.assertEqual(json.loads(self.state_file.read_text())["parked_floats"], [])

    def test_default_state_and_lock_are_scoped_to_the_full_niri_socket(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            other = MockDesktop(root / "niri.sock", root / "nirius.sock")
            self.addCleanup(other.close)
            self.reset_case([make_win(10, focused=True, floating=True)])
            other.reset([make_win(10, ws=9, floating=True), make_win(20, focused=True, floating=True)])
            env = dict(self.no_nirius_env, XDG_RUNTIME_DIR=tmp)
            del env["NIRI_FLOAT_CTL_STATE"]
            other_env = dict(env, NIRI_SOCKET=other.niri_sock)

            # Hold one session inside its locked snapshot. The other must be
            # able to park a window before the first session resumes.
            waiting = threading.Event()
            resume = threading.Event()

            def pause_snapshot(_key):
                waiting.set()
                resume.wait(timeout=5)

            self.desk.niri_override = pause_snapshot
            with subprocess.Popen([BIN_PATH, "float-hide"], env=env, stderr=subprocess.PIPE) as first:
                try:
                    self.assertTrue(waiting.wait(timeout=5))
                    second = run_ctl(["float-hide"], other_env, timeout=1.5)
                    self.assertEqual(second.returncode, 0, second.stderr)
                    self.assertEqual(other.workspace_of(20), 9)
                    self.assertIsNone(first.poll())
                finally:
                    resume.set()
                    self.desk.niri_override = None
                _, stderr = first.communicate(timeout=5)
                self.assertEqual(first.returncode, 0, stderr)

            self.assertEqual(self.desk.workspace_of(10), 9)
            self.assertEqual(run_ctl(["float-hide"], other_env).returncode, 0)
            self.assertEqual(other.workspace_of(20), 1)
            self.assertEqual(other.workspace_of(10), 9)
            self.assertEqual(run_ctl(["float-hide"], env).returncode, 0)
            self.assertEqual(self.desk.workspace_of(10), 1)

    def test_state_argument_overrides_environment(self):
        self.reset_case([make_win(10, focused=True, floating=True)])
        with tempfile.TemporaryDirectory() as tmp:
            state = pathlib.Path(tmp) / "override"
            res = run_ctl(["--state", str(state), "float-hide"], self.no_nirius_env)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(json.loads(state.read_text())["parked_floats"], [{"id": 10, "ws": 1}])
            self.assertFalse(self.state_file.exists())

    def test_focus_comes_from_windows_and_retries_only_bounded_workspace_disagreement(self):
        self.reset_case([make_win(10, focused=True, floating=True), make_win(20, floating=True)])
        # A separate focus query would still report the stale window.
        self.desk.niri_focused_window_override = {
            "Ok": {"FocusedWindow": make_win(10, focused=True, floating=True)}
        }
        wrong = [dict(ws, is_focused=ws["id"] == 2) for ws in self.desk.state["workspaces"]]

        def change_focus(key):
            if key == "Workspaces":
                self.desk.niri_override = None
                self.desk.focus_window(20)
                return {"Ok": {"Workspaces": wrong}}

        self.desk.niri_override = change_focus
        res = run_ctl(["scratchpad-toggle"], self.no_nirius_env)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.workspace_of(20), 9)
        self.assertEqual(json.loads(self.state_file.read_text())["hidden_ids"], [20])

        self.reset_case([make_win(10, focused=True, floating=True)])
        self.desk.state["workspaces"][0]["active_window_id"] = 11
        res = run_ctl(["float-hide"], self.env, timeout=2)
        self.assertEqual(res.returncode, 1)
        self.assertIn("focus disagree", res.stderr)
        self.assertEqual(self.desk.niri_actions(), [])
        self.assertEqual(self.desk.nirius_reqs, [])
        self.assertFalse(self.state_file.exists())

    def test_fallback_recovers_parked_floats_before_handoff_to_arriving_daemon(self):
        self.reset_case([make_win(10, focused=True, floating=True)])
        self.assertEqual(run_ctl(["float-hide"], self.no_nirius_env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(10), 9)
        self.assertEqual(run_ctl(["float-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(self.desk.nirius_reqs, [])
        self.assertEqual(run_ctl(["float-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.parked_floats, {10: 1})

    def test_fallback_keeps_scratchpad_membership_until_explicit_release(self):
        self.reset_case([make_win(10, focused=True, floating=True)])
        self.assertEqual(run_ctl(["scratchpad-toggle"], self.no_nirius_env).returncode, 0)
        self.assertEqual(run_ctl(["scratchpad-hide"], self.env).returncode, 0)
        self.assertEqual(self.desk.workspace_of(10), 1)
        self.assertEqual(run_ctl(["scratchpad-toggle"], self.env).returncode, 0)
        self.assertEqual(self.desk.nirius_reqs, [])
        self.assertEqual(json.loads(self.state_file.read_text())["hidden_ids"], [])
        self.assertEqual(run_ctl(["scratchpad-toggle"], self.env).returncode, 0)
        self.assertEqual(self.desk.scratchpad_ids, [10])

    def test_missing_daemon_does_not_enter_empty_fallback(self):
        for hide, recover in (("float-hide", "float-hide"), ("scratchpad-toggle", "scratchpad-hide")):
            with self.subTest(hide=hide):
                self.reset_case([make_win(10, focused=True, floating=True)])
                self.assertEqual(run_ctl([hide], self.env).returncode, 0)
                self.assertEqual(self.desk.workspace_of(10), 9)
                before = self.state_file.read_bytes()
                result = run_ctl([recover], self.no_nirius_env)
                self.assertEqual(result.returncode, 1)
                self.assertIn("cannot recover daemon-owned windows", result.stderr)
                self.assertEqual(self.state_file.read_bytes(), before)
                self.assertEqual(run_ctl([recover], self.env).returncode, 0)
                self.assertEqual(self.desk.workspace_of(10), 1)

    def test_malformed_desktop_collections_never_prune_or_issue_actions(self):
        missing_floating = make_win(20)
        del missing_floating["is_floating"]
        for query, bad_item in (
            ("Windows", None),
            ("Windows", missing_floating),
            ("Windows", make_win(20, floating="false")),
            ("Windows", make_win(20, ws=-1)),
            ("Windows", make_win(20, focused="yes")),
            ("Windows", make_win(-1)),
            ("Windows", make_win(0)),
            ("Windows", make_win(10)),
            ("Workspaces", "broken"),
            ("Workspaces", {"id": 20, "idx": 2, "output": "eDP-1", "is_focused": 0}),
            ("Workspaces", {"id": -1, "idx": 2, "output": "eDP-1", "is_focused": False}),
            ("Workspaces", {"id": 20, "idx": "2", "output": "eDP-1", "is_focused": False}),
        ):
            with self.subTest(query=query, bad_item=bad_item):
                self.reset_case([make_win(10, focused=True, floating=True)])
                self.desk.state[query.lower()].append(bad_item)
                original = b'{"hidden_ids":[20,999],"parked_floats":[{"id":30,"ws":1}]}'
                self.state_file.write_bytes(original)
                for command in ("float", "float-hide", "scratchpad-toggle", "scratchpad-hide"):
                    result = run_ctl([command], self.env)
                    self.assertEqual(result.returncode, 1, (command, result.stderr))
                self.assertEqual(self.state_file.read_bytes(), original)
                self.assertEqual(self.desk.niri_actions(), [])
                self.assertEqual(self.desk.nirius_reqs, [])

    def test_malformed_scratchpad_rows_cannot_authorize_removals(self):
        row = 'id: 999, app-id: Some("app"), title: Some("t"), on workspace: Some(1)'
        for bad in ("bad row", "id: 20", "20oops", "-20", "0", "18446744073709551616", "999"):
            with self.subTest(bad=bad):
                self.reset_case([make_win(10, focused=True, floating=True)])
                self.desk.list_override = {"Ok": row + "\n" + (
                    bad if bad in ("bad row", "id: 20") else row.replace("999", bad)
                )}
                result = run_ctl(["float-hide"], self.env)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(self.desk.nirius_reqs, ["ListScratchpad"])
                self.assertEqual(self.desk.niri_actions(), [])
                self.assertFalse(self.state_file.exists())

    def test_unexpected_ok_variants_do_not_count_as_success(self):
        for key in ("Windows", "Workspaces", "FocusedOutput", "MoveWindowToFloating"):
            with self.subTest(key=key):
                self.reset_case([make_win(10, focused=True)])
                self.desk.niri_override = lambda name: {"Ok": {"Version": "x"}} if name == key else None
                result = run_ctl(["float"], self.no_nirius_env)
                self.assertEqual(result.returncode, 1)
                self.assertFalse(self.desk.is_floating(10))
                self.assertFalse(self.state_file.exists())

    def test_save_failure_blocks_stashing_and_fails_regular_float(self):
        for command in ("float-hide", "scratchpad-toggle", "float"):
            with self.subTest(command=command), tempfile.TemporaryDirectory() as tmp:
                self.reset_case([make_win(10, focused=True, floating=command != "float")])
                # The lock name fits NAME_MAX but the staged save name does not.
                path = pathlib.Path(tmp) / ("s" * 248)
                result = run_ctl([command, "--state", str(path)], self.no_nirius_env)
                self.assertEqual(result.returncode, 1)
                self.assertIn("failed to stage state", result.stderr)
                self.assertNotIn("MoveWindowToWorkspace", self.desk.niri_action_names())
                self.assertFalse(path.exists())

    def test_explicit_rejection_rolls_back_only_the_failed_reservation(self):
        self.reset_case([make_win(10, floating=True), make_win(20, floating=True), make_win(30, floating=True)])
        reservations = []

        def reject_second(key):
            if key == "MoveWindowToWorkspace":
                reservations.append(json.loads(self.state_file.read_text())["parked_floats"])
                if len(reservations) == 2:
                    return {"Err": "move rejected"}

        self.desk.niri_override = reject_second
        self.assertEqual(run_ctl(["float-hide"], self.no_nirius_env).returncode, 1)
        first = {"id": 10, "ws": 1}
        self.assertEqual(reservations, [[first], [first, {"id": 20, "ws": 1}]])
        self.assertEqual(json.loads(self.state_file.read_text())["parked_floats"], [first])
        self.assertEqual([self.desk.workspace_of(w) for w in (10, 20, 30)], [9, 1, 1])

        self.reset_case([make_win(10, focused=True, floating=True)])
        self.desk.niri_override = lambda key: {"Err": "move rejected"} if key == "MoveWindowToWorkspace" else None
        self.assertEqual(run_ctl(["scratchpad-toggle"], self.no_nirius_env).returncode, 1)
        self.assertEqual(json.loads(self.state_file.read_text())["hidden_ids"], [])

    def test_uncertain_move_keeps_recovery_even_if_reply_is_lost_or_malformed(self):
        for command in ("float-hide", "scratchpad-toggle"):
            for disconnect in (True, False):
                with self.subTest(command=command, disconnect=disconnect):
                    self.reset_case([make_win(10, focused=True, floating=True)])
                    if disconnect:
                        self.desk.niri_drop_on_request = lambda req: (
                            isinstance(req, dict) and "MoveWindowToWorkspace" in req.get("Action", {})
                        )
                    else:
                        self.desk.niri_override = lambda key: (
                            {"Ok": {"Windows": []}} if key == "MoveWindowToWorkspace" else None
                        )
                    result = run_ctl([command], self.no_nirius_env)
                    self.assertEqual(result.returncode, 1)
                    saved = json.loads(self.state_file.read_text())
                    if command == "float-hide":
                        self.assertEqual(saved["parked_floats"], [{"id": 10, "ws": 1}])
                    else:
                        self.assertEqual(saved["hidden_ids"], [10])
                    self.assertEqual(self.desk.niri_action_names(), ["MoveWindowToWorkspace"])

    def test_transport_disconnect_closes_connection_and_halts_follow_up_actions(self):
        self.reset_case([make_win(10, ws=1, focused=True, floating=False)])
        self.desk.niri_drop_on_request = lambda req: req == "FocusedOutput"
        res = run_ctl(["float"], self.no_nirius_env)
        self.assertEqual(res.returncode, 1)
        self.assertIn("niri IPC read failed", res.stderr)
        self.assertEqual(self.desk.niri_action_names(), [])
        self.assertFalse(self.desk.is_floating(10))

        self.reset_case([
            make_win(10, ws=1, focused=True, floating=True, pos=[180.0, 180.0]),
            make_win(20, ws=1, floating=True, pos=[240.0, 240.0]),
            make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
        ])
        self.desk.niri_drop_on_request = (
            lambda req: isinstance(req, dict) and "MoveWindowToWorkspace" in req.get("Action", {})
        )
        res = run_ctl(["float-hide"], self.no_nirius_env)
        self.assertEqual(res.returncode, 1)
        self.assertEqual(self.desk.niri_action_names(), ["MoveWindowToWorkspace"])

    def test_corrupt_state_field_types_and_entries_are_not_overwritten(self):
        self.reset_case([
            make_win(10, ws=1, focused=True, floating=True, pos=[180.0, 180.0]),
            make_win(30, ws=1, floating=False, pos=[0.0, 33.0]),
        ])
        for bad_json in (
            '{"hidden_ids":"bad"}',
            '{"floated_ids":[10,-1]}',
            '{"parked_floats":[{"id":10,"ws":"bad"}]}',
        ):
            self.state_file.write_text(bad_json, encoding="utf-8")
            res = run_ctl(["float-hide"], self.no_nirius_env)
            self.assertEqual(res.returncode, 1, bad_json)
            self.assertIn("malformed state field", res.stderr, bad_json)
            self.assertEqual(self.state_file.read_text(encoding="utf-8"), bad_json, bad_json)
            self.assertEqual(self.desk.workspace_of(10), 1, bad_json)


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(NiriFloatCtlTests)
    result = unittest.TextTestRunner(stream=sys.stderr, verbosity=1).run(suite)
    if not result.wasSuccessful():
        raise SystemExit(1)
    print("NIRI_FLOAT_CTL_TESTS_PASSED")
