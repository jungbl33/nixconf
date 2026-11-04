{
  lib,
  orion,
  pkgs,
}:
let
  orionCfg = orion.config;
  orionHjem = orionCfg.hjem.users.jungblee;
  hjemCli = lib.getExe orionCfg.hjem.cli.package;
  activateScript =
    pkgs.writeText "orion-hjem-activate-script"
      orionCfg.systemd.services."hjem-activate@".script;
  zedSyncUnit = orionHjem.xdg.config.files."systemd/user/zed-settings-sync.service".source;
  nuEnv = orionHjem.xdg.config.files."nushell/env.nu".source;
  orionHelixConfig = orionHjem.xdg.config.files."helix/config.toml".source;
in
assert lib.assertMsg (
  !(orion.options ? home-manager)
) "Orion must not import Home Manager once migrated to Hjem.";
assert lib.assertMsg orionHjem.enable "Orion Hjem must be enabled for jungblee.";
assert lib.assertMsg (
  !orionCfg.hjem.clobberByDefault && !orionHjem.clobberFiles
) "Orion Hjem must keep clobberFiles disabled by default.";
assert lib.assertMsg (!orionCfg.programs.nano.defaultEditor)
  "Orion Hjem hosts must disable NixOS's global EDITOR=nano default so Hjem's EDITOR=hx takes effect.";
pkgs.runCommand "orion-hjem-contract" { } ''
  ${lib.getExe pkgs.python3} - \
    ${lib.escapeShellArg "${activateScript}"} \
    ${lib.escapeShellArg hjemCli} \
    ${lib.escapeShellArg "${zedSyncUnit}"} \
    ${lib.escapeShellArg "${orionHelixConfig}"} \
    ${lib.escapeShellArg (lib.getExe pkgs.jujutsu)} \
    ${lib.escapeShellArg (lib.getExe pkgs.tmux)} <<'PY'
  import json
  import os
  import re
  import shutil
  import subprocess
  import sys
  import tempfile
  import tomllib
  from pathlib import Path

  activate_script_path, hjem_cli, zed_unit_path, helix_cfg_path, jj_bin, tmux_bin = sys.argv[1:]

  script_text = Path(activate_script_path).read_text(encoding="utf-8")
  match = re.search(r'new_manifest="(/nix/store/[^"]+-hjem-manifests)/manifest-\$1\.json"', script_text)
  assert match, f"could not locate CUE-validated manifest store path in:\n{script_text}"
  manifest_src = Path(match.group(1)) / "manifest-jungblee.json"
  manifest_data = json.loads(manifest_src.read_text(encoding="utf-8"))
  assert manifest_data["version"] == 3 and len(manifest_data["files"]) > 15, manifest_data

  # Verify Helix OSC 52 overlay parses cleanly.
  helix_cfg = tomllib.loads(Path(helix_cfg_path).read_text(encoding="utf-8"))
  assert helix_cfg["editor"]["line-number"] == "relative"
  assert helix_cfg["editor"]["clipboard-provider"]["custom"]["yank"]["args"] == ["paste"]
  assert helix_cfg["editor"]["clipboard-provider"]["custom"]["paste"]["args"] == ["copy"]

  def run_hjem_switch(manifest_path: Path, state_path: Path, expect_ok: bool = True):
      # Mirror NixOS's exact two-unit flow: activate --skip-state-update, then update-state.
      act = subprocess.run(
          [
              hjem_cli,
              "internal",
              "activate",
              "--manifest",
              str(manifest_path),
              "--state",
              str(state_path),
              "--skip-state-update",
              "--prefix",
              ".backup-",
              "--json",
          ],
          capture_output=True,
          text=True,
          timeout=15,
      )
      if not expect_ok:
          assert act.returncode != 0, (act.stdout, act.stderr)
          return act
      assert act.returncode == 0, (act.stdout, act.stderr)
      upd = subprocess.run(
          [
              hjem_cli,
              "internal",
              "update-state",
              "--manifest",
              str(manifest_path),
              "--state",
              str(state_path),
              "--json",
          ],
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert upd.returncode == 0, (upd.stdout, upd.stderr)
      return act

  # Simulate first-time Home Manager -> Hjem cutover, incremental v1 -> v2 updates,
  # clobber protection, and wiped-home second-login recovery in an isolated fake $HOME.
  with tempfile.TemporaryDirectory(prefix="orion-hjem-") as tmp:
      root = Path(tmp)
      fake_home = root / "home"
      fake_home.mkdir()
      state_file = root / "state/manifest-jungblee.json"
      rewritten_manifest = root / "manifest-jungblee.json"

      # Pre-populate legacy Home Manager symlinks, an unmanaged regular file,
      # an unrelated sibling user unit (like bot-bus), and live T3 state dir contents.
      hm_fake_store = root / "old-hm-files"
      for rel in (
          ".ssh/rc",
          ".config/helix/config.toml",
          ".config/tmux/tmux.conf",
          ".config/systemd/user/t3code.service",
          ".config/systemd/user/graphical-session.target.wants/t3code.service",
      ):
          old_src = hm_fake_store / rel
          old_src.parent.mkdir(parents=True, exist_ok=True)
          old_src.write_text("legacy-hm\n", encoding="utf-8")
          dst = fake_home / rel
          dst.parent.mkdir(parents=True, exist_ok=True)
          dst.symlink_to(old_src)

      (fake_home / ".bashrc").write_text("# user local bashrc\n", encoding="utf-8")
      unrelated_unit = fake_home / ".config/systemd/user/bot-bus-telegram.service"
      unrelated_unit.parent.mkdir(parents=True, exist_ok=True)
      unrelated_unit.write_text("[Unit]\nDescription=keep\n", encoding="utf-8")
      live_t3_marker = fake_home / ".local/state/t3code/orion/live.db"
      live_t3_marker.parent.mkdir(parents=True, exist_ok=True)
      os.chmod(live_t3_marker.parent, 0o700)
      live_t3_marker.write_text("precious-state", encoding="utf-8")

      rewritten_files = []
      for entry in manifest_data["files"]:
          item = dict(entry)
          assert item["target"].startswith("/home/jungblee/"), item
          item["target"] = str(fake_home / item["target"].removeprefix("/home/jungblee/"))
          rewritten_files.append(item)
      rewritten_manifest.write_text(
          json.dumps({"version": manifest_data["version"], "files": rewritten_files}, indent=2),
          encoding="utf-8",
      )

      # 1. First switch over legacy HM symlinks + unmanaged regular file.
      act1 = run_hjem_switch(rewritten_manifest, state_file)
      assert json.loads(act1.stdout)["mode"] == "first"

      # Unmanaged regular file must be backed up intact; unrelated files & live T3 state untouched.
      assert (fake_home / ".backup-.bashrc").read_text(encoding="utf-8") == "# user local bashrc\n"
      assert unrelated_unit.read_text(encoding="utf-8") == "[Unit]\nDescription=keep\n"
      assert live_t3_marker.read_text(encoding="utf-8") == "precious-state"

      for rel in (
          ".bashrc",
          ".ssh/config",
          ".ssh/rc",
          ".config/helix/config.toml",
          ".config/helix/languages.toml",
          ".config/tmux/tmux.conf",
          ".config/jj/config.toml",
          ".config/jj/conf.d/10-identity.toml",
          ".config/jj/conf.d/20-signing.toml",
          ".config/jjui/config.toml",
          ".config/starship.toml",
          ".config/nushell/config.nu",
          ".config/nushell/env.nu",
          ".config/mimeapps.list",
          ".config/environment.d/10-hjem.conf",
          ".config/systemd/user/study-board.service",
          ".config/systemd/user/default.target.wants/study-board.service",
          ".config/systemd/user/t3code.service",
          ".config/systemd/user/graphical-session.target.wants/t3code.service",
          ".local/state/codex/t3-orion/AGENTS.md",
          ".local/state/codex/t3-orion/config.toml",
          ".local/state/codex/t3-orion/auth.json",
      ):
          p = fake_home / rel
          assert p.is_symlink(), f"expected symlink at {rel}"
          assert "old-hm-files" not in os.readlink(p), f"legacy HM symlink not replaced: {rel}"

      assert (fake_home / ".local/state/t3code/orion").is_dir()
      assert ((fake_home / ".local/state/t3code/orion").stat().st_mode & 0o777) == 0o700
      assert (fake_home / ".local/state/codex/t3-orion").is_dir()
      assert ((fake_home / ".local/state/codex/t3-orion").stat().st_mode & 0o777) == 0o700

      # Verify real `jj` merges config.toml + conf.d/{10-identity,20-signing}.toml.
      jj_env = {"HOME": str(fake_home), "XDG_CONFIG_HOME": str(fake_home / ".config"), "PATH": os.environ["PATH"]}
      for key, expected in (
          ("ui.editor", "hx"),
          ("user.name", "jungblee"),
          ("signing.backend", "ssh"),
          ("fsmonitor.backend", "watchman"),
      ):
          out = subprocess.check_output([jj_bin, "config", "get", key], env=jj_env, text=True).strip()
          assert out == expected, (key, out, expected)

      # Verify tmux reload binding works under an explicit XDG_CONFIG_HOME.
      tmux_sock = f"hjem-test-{os.getpid()}"
      tmux_env = {"HOME": str(root / "empty-home"), "XDG_CONFIG_HOME": str(fake_home / ".config"), "PATH": os.environ["PATH"]}
      (root / "empty-home").mkdir()
      try:
          subprocess.run(
              [tmux_bin, "-L", tmux_sock, "-f", str(fake_home / ".config/tmux/tmux.conf"), "new-session", "-d", "-s", "t", "sleep 10"],
              env=tmux_env,
              check=True,
          )
          reload_res = subprocess.run(
              [tmux_bin, "-L", tmux_sock, "source-file", "-F", "#{?#{!=:#{E:TMUX_CONF},},#{E:TMUX_CONF},#{?#{!=:#{E:XDG_CONFIG_HOME},},#{E:XDG_CONFIG_HOME},#{E:HOME}/.config}/tmux/tmux.conf}"],
              env=tmux_env,
              capture_output=True,
              text=True,
          )
          assert reload_res.returncode == 0, reload_res.stderr
      finally:
          subprocess.run([tmux_bin, "-L", tmux_sock, "kill-server"], env=tmux_env, capture_output=True)

      # 2. Second switch with identical manifest must be incremental & idempotent.
      act2 = run_hjem_switch(rewritten_manifest, state_file)
      assert json.loads(act2.stdout)["mode"] == "incremental"

      # 3. Manifest v1 -> v2 update with clobber=false: must refuse to overwrite a locally modified target.
      v2_source = root / "v2-starship.toml"
      v2_source.write_text("add_newline = false\n", encoding="utf-8")
      v2_files = []
      for item in rewritten_files:
          copy_item = dict(item)
          if copy_item["target"].endswith("/starship.toml"):
              copy_item["source"] = str(v2_source)
          v2_files.append(copy_item)
      v2_manifest = root / "manifest-v2.json"
      v2_manifest.write_text(json.dumps({"version": 3, "files": v2_files}, indent=2), encoding="utf-8")

      starship_target = fake_home / ".config/starship.toml"
      starship_target.unlink()
      starship_target.write_text("# user edited starship\n", encoding="utf-8")
      refused_act = run_hjem_switch(v2_manifest, state_file, expect_ok=False)
      combined_err = refused_act.stdout + refused_act.stderr
      assert "clobber is disabled" in combined_err or "differ from the old manifest" in combined_err, (
          refused_act.returncode,
          refused_act.stdout,
          refused_act.stderr,
      )
      assert starship_target.read_text(encoding="utf-8") == "# user edited starship\n"

      # 4. Wiped-home / fresh-login recovery with existing state manifest recreates all links & dirs.
      shutil.rmtree(fake_home)
      fake_home.mkdir()
      act_recover = run_hjem_switch(rewritten_manifest, state_file)
      assert json.loads(act_recover.stdout)["mode"] == "incremental"
      assert (fake_home / ".bashrc").is_symlink()
      assert (fake_home / ".config/systemd/user/t3code.service").is_symlink()
      assert ((fake_home / ".local/state/t3code/orion").stat().st_mode & 0o777) == 0o700

      # 5. Exercise zed-settings-sync against JSONC comments, trailing commas, local overrides,
      #    declarative-key restoration, and symlink refusal.
      unit_text = Path(zed_unit_path).read_text(encoding="utf-8")
      exec_match = re.search(r"^ExecStart=(.+)$", unit_text, re.MULTILINE)
      assert exec_match, unit_text
      sync_src = Path(exec_match.group(1).strip()).read_text(encoding="utf-8")
      sync_harness = root / "zed-sync"
      sync_harness.write_text(sync_src.replace("/home/jungblee", str(fake_home)), encoding="utf-8")
      sync_harness.chmod(0o700)

      zed_file = fake_home / ".config/zed/settings.json"
      zed_file.parent.mkdir(parents=True, exist_ok=True)
      zed_file.write_text(
          '{\n'
          '  // Zed JSONC line comment with "quoted // string"\n'
          '  "document_folding_ranges": "off",\n'
          '  /* block comment */\n'
          '  "lsp": { "ty": { "binary": { "path": "/custom/python3" }, }, },\n'
          '  "custom_keep": "http://example.com//keep",\n'
          '}\n',
          encoding="utf-8",
      )
      subprocess.run([str(sync_harness)], check=True, timeout=10)
      assert (zed_file.stat().st_mode & 0o777) == 0o600
      merged = json.loads(zed_file.read_text(encoding="utf-8"))
      assert merged["custom_keep"] == "http://example.com//keep"
      assert merged["document_folding_ranges"] == "on"
      assert merged["lsp"]["ty"]["binary"]["path"] == "/custom/python3"
      assert merged["lsp"]["ty"]["settings"]["diagnosticMode"] == "workspace"
      assert merged["languages"]["Python"]["formatter"]["language_server"]["name"] == "ruff"

      zed_file.unlink()
      unrelated = root / "unrelated.json"
      unrelated.write_text("{}", encoding="utf-8")
      zed_file.symlink_to(unrelated)
      refused = subprocess.run([str(sync_harness)], capture_output=True, text=True, timeout=10)
      assert refused.returncode != 0 and "refusing to overwrite symlink" in refused.stderr
  PY

  # Verify Nushell env.nu loads defaults, preserves caller overrides, and still sets
  # TMUX_TMPDIR even when launched from a login shell where __HJEM_SESS_VARS_SOURCED=1.
  env -i HOME="$TMPDIR" PATH="${lib.makeBinPath [ pkgs.coreutils ]}" \
    EDITOR="custom-editor" STARSHIP_CONFIG="/custom/starship.toml" \
    XDG_RUNTIME_DIR="/run/user/1234" \
    ${lib.getExe pkgs.nushell} --no-config-file -c '
      source ${nuEnv}
      if $env.EDITOR != "custom-editor" {
        error make { msg: "env.nu clobbered caller EDITOR override" }
      }
      if $env.STARSHIP_CONFIG != "/custom/starship.toml" {
        error make { msg: "env.nu clobbered caller STARSHIP_CONFIG override" }
      }
      if $env.TMUX_TMPDIR != "/run/user/1234" {
        error make { msg: "env.nu failed to set TMUX_TMPDIR" }
      }
      for key in ["VISUAL" "NH_FLAKE" "T3CODE_CLOUDFLARED_PATH"] {
        if ($env | get --optional $key | is-empty) {
          error make { msg: $"Orion Nushell env.nu did not set ($key)" }
        }
      }
    '
  env -i HOME="$TMPDIR" PATH="${lib.makeBinPath [ pkgs.coreutils ]}" \
    __HJEM_SESS_VARS_SOURCED="1" XDG_RUNTIME_DIR="/run/user/1234" \
    ${lib.getExe pkgs.nushell} --no-config-file -c '
      source ${nuEnv}
      if $env.TMUX_TMPDIR != "/run/user/1234" {
        error make { msg: "env.nu skipped TMUX_TMPDIR when __HJEM_SESS_VARS_SOURCED=1" }
      }
    '
  touch "$out"
''
