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
  torvaldsCfg = torvalds.config;
  torvaldsHjem = torvaldsCfg.hjem.users.jungblee;
  hjemCli = lib.getExe torvaldsCfg.hjem.cli.package;
  activateScript =
    pkgs.writeText "torvalds-hjem-activate-script"
      torvaldsCfg.systemd.services."hjem-activate@".script;
  zedSyncUnit = torvaldsHjem.xdg.config.files."systemd/user/zed-settings-sync.service".source;
  obsidianSyncUnit =
    torvaldsHjem.xdg.config.files."systemd/user/obsidian-settings-sync.service".source;
  dconfProfile = "${torvaldsCfg.environment.etc.dconf.source}/profile/user";
  torvaldsHelixConfig = torvaldsHjem.xdg.config.files."helix/config.toml".source;
in
assert lib.assertMsg (lib.all (host: !(host.options ? home-manager) && !(host.options ? stylix)) (
  builtins.attrValues workstations
)) "Workstations must not import Home Manager or Stylix once migrated to Hjem.";
assert lib.assertMsg (lib.all
  (
    host:
    host.config.hjem.users.jungblee.enable
    && !host.config.hjem.clobberByDefault
    && !host.config.hjem.users.jungblee.clobberFiles
    && !host.config.programs.nano.defaultEditor
  )
  (builtins.attrValues workstations)
) "Workstations must enable Hjem for jungblee with clobberFiles and nano defaultEditor disabled.";
pkgs.runCommand "workstation-hjem-contract"
  {
    nativeBuildInputs = [ pkgs.dconf ];
  }
  ''
    # Verify compiled system dconf defaults set cursor/font/icon without locking
    # or forcing runtime gtk-theme / color-scheme (owned by Noctalia).
    dconf_dump="$(DCONF_PROFILE=${lib.escapeShellArg "${dconfProfile}"} dconf dump /)"
    for expected in \
      "cursor-size=64" \
      "cursor-theme='Maple'" \
      "font-name='Sarasa Gothic J 12'" \
      "icon-theme='WhiteSur'"; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" <<<"$dconf_dump"; then
        echo "compiled workstation dconf profile missing: $expected" >&2
        printf '%s\n' "$dconf_dump" >&2
        exit 1
      fi
    done
    if ${pkgs.gnugrep}/bin/grep -Eq '^(gtk-theme|color-scheme)=' <<<"$dconf_dump"; then
      echo "compiled workstation dconf profile must not override runtime gtk-theme or color-scheme" >&2
      exit 1
    fi

    ${lib.getExe pkgs.python3} - \
      ${lib.escapeShellArg "${activateScript}"} \
      ${lib.escapeShellArg hjemCli} \
      ${lib.escapeShellArg "${zedSyncUnit}"} \
      ${lib.escapeShellArg "${obsidianSyncUnit}"} \
      ${lib.escapeShellArg "${torvaldsHelixConfig}"} <<'PY'
    import json
    import os
    import re
    import subprocess
    import sys
    import tempfile
    import tomllib
    from pathlib import Path

    activate_script_path, hjem_cli, zed_unit_path, obsidian_unit_path, helix_cfg_path = sys.argv[1:]

    # Verify desktop Helix overlay carries Noctalia theme and Wayland clipboard.
    helix_cfg = tomllib.loads(Path(helix_cfg_path).read_text(encoding="utf-8"))
    assert helix_cfg["theme"] == "noctalia", helix_cfg
    assert helix_cfg["editor"]["line-number"] == "relative"
    assert helix_cfg["editor"]["clipboard-provider"] == "wayland"

    script_text = Path(activate_script_path).read_text(encoding="utf-8")
    match = re.search(r'new_manifest="(/nix/store/[^"]+-hjem-manifests)/manifest-\$1\.json"', script_text)
    assert match, f"could not locate CUE-validated manifest store path in:\n{script_text}"
    manifest_src = Path(match.group(1)) / "manifest-jungblee.json"
    manifest_data = json.loads(manifest_src.read_text(encoding="utf-8"))
    assert manifest_data["version"] == 3 and len(manifest_data["files"]) > 30, len(manifest_data["files"])

    def run_hjem_switch(manifest_path: Path, state_path: Path, expect_ok: bool = True):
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

    with tempfile.TemporaryDirectory(prefix="workstation-hjem-") as tmp:
        root = Path(tmp)
        fake_home = root / "home"
        fake_home.mkdir()
        state_file = root / "state/manifest-jungblee.json"
        rewritten_manifest = root / "manifest-jungblee.json"

        # Seed legacy Home Manager symlinks, an unmanaged file, and Noctalia-owned mutable files.
        hm_fake_store = root / "old-hm-files"
        for rel in (
            ".config/niri/config.kdl",
            ".config/noctalia/config.toml",
            ".config/ghostty/config",
            ".config/vesktop/settings.json",
            ".config/systemd/user/t3code.service",
        ):
            old_src = hm_fake_store / rel
            old_src.parent.mkdir(parents=True, exist_ok=True)
            old_src.write_text("legacy-hm\n", encoding="utf-8")
            dst = fake_home / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.symlink_to(old_src)

        (fake_home / ".bashrc").write_text("# local bashrc\n", encoding="utf-8")
        noctalia_bat = fake_home / ".config/bat/config"
        noctalia_bat.parent.mkdir(parents=True, exist_ok=True)
        noctalia_bat.write_text("--theme=noctalia\n", encoding="utf-8")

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

        # 1. First switch over legacy HM workstation home.
        act1 = run_hjem_switch(rewritten_manifest, state_file)
        assert json.loads(act1.stdout)["mode"] == "first"
        assert (fake_home / ".backup-.bashrc").read_text(encoding="utf-8") == "# local bashrc\n"
        assert noctalia_bat.read_text(encoding="utf-8") == "--theme=noctalia\n"

        for rel in (
            ".ssh/config",
            ".icons/default/index.theme",
            ".local/share/icons/default/index.theme",
            ".config/niri/config.kdl",
            ".config/wlr-which-key/config.yaml",
            ".config/noctalia/config.toml",
            ".config/noctalia/10-shared-ui.toml",
            ".config/luciole/config.toml",
            ".config/ghostty/config",
            ".config/gtk-3.0/gtk.css",
            ".config/gtk-3.0/settings.ini",
            ".config/gtk-4.0/gtk.css",
            ".config/gtk-4.0/settings.ini",
            ".config/qt5ct/qt5ct.conf",
            ".config/qt6ct/qt6ct.conf",
            ".config/btop/btop.conf",
            ".config/aerc/aerc.conf",
            ".config/aerc/accounts.conf",
            ".config/vesktop/settings.json",
            ".config/vesktop/settings/settings.json",
            ".config/bat/syntaxes/ghostty.sublime-syntax",
            ".config/mimeapps.list",
            ".config/systemd/user/app-com.mitchellh.ghostty.service",
            ".config/systemd/user/app-com.mitchellh.ghostty.service.d/50-nixconf-session.conf",
            ".config/systemd/user/app-com.mitchellh.ghostty.service.d/55-onepassword.conf",
            ".config/systemd/user/app-com.mitchellh.ghostty.service.d/overrides.conf",
            ".config/systemd/user/aven-daemon.service.d/shutdown-timeout.conf",
            ".config/systemd/user/t3code.service",
            ".config/systemd/user/zed-settings-sync.service",
            ".config/systemd/user/obsidian-settings-sync.service",
            ".config/systemd/user/bat-cache-build.service",
        ):
            p = fake_home / rel
            assert p.is_symlink(), f"expected symlink at {rel}"
            assert "old-hm-files" not in os.readlink(p), f"legacy HM symlink not replaced: {rel}"

        # Static starship.toml must stay disabled so Noctalia owns dynamic prompt.
        assert not (fake_home / ".config/starship.toml").exists()

        # .ssh/config must merge grimoire + orion + vega cleanly.
        ssh_text = (fake_home / ".ssh/config").read_text(encoding="utf-8")
        for host_block in ("Host grimoire", "Host orion", "Host vega"):
            assert host_block in ssh_text, ssh_text

        # 2. Vesktop themedSplash overwrite recovery (clobber=true on vesktop/settings.json only).
        vesktop_settings = fake_home / ".config/vesktop/settings.json"
        vesktop_settings.unlink()
        vesktop_settings.write_text('{"splashColor":"#000"}\n', encoding="utf-8")
        act2 = run_hjem_switch(rewritten_manifest, state_file)
        assert json.loads(act2.stdout)["mode"] == "incremental"
        assert vesktop_settings.is_symlink(), "vesktop/settings.json must be restored via clobber=true"

        # 3. Ordinary file with clobber=false must still refuse overwrite on manifest update.
        v2_gtk = root / "v2-gtk.ini"
        v2_gtk.write_text("[Settings]\ngtk-font-name=Test 11\n", encoding="utf-8")
        v2_files = []
        for item in rewritten_files:
            copy_item = dict(item)
            if copy_item["target"].endswith("/gtk-3.0/settings.ini"):
                copy_item["source"] = str(v2_gtk)
            v2_files.append(copy_item)
        v2_manifest = root / "manifest-v2.json"
        v2_manifest.write_text(json.dumps({"version": 3, "files": v2_files}, indent=2), encoding="utf-8")
        gtk_ini = fake_home / ".config/gtk-3.0/settings.ini"
        orig_gtk_link = os.readlink(gtk_ini)
        gtk_ini.unlink()
        gtk_ini.write_text("# user edited gtk\n", encoding="utf-8")
        refused = run_hjem_switch(v2_manifest, state_file, expect_ok=False)
        assert "clobber is disabled" in (refused.stdout + refused.stderr) or "differ from the old manifest" in (refused.stdout + refused.stderr)

        # 3b. Restore managed link, advance v1 -> v2, roll back v2 -> v1, and forward v1 -> v2.
        gtk_ini.unlink()
        gtk_ini.symlink_to(orig_gtk_link)
        run_hjem_switch(v2_manifest, state_file)
        assert gtk_ini.is_symlink() and os.readlink(gtk_ini) == str(v2_gtk)
        run_hjem_switch(rewritten_manifest, state_file)
        assert gtk_ini.is_symlink() and os.readlink(gtk_ini) == orig_gtk_link
        run_hjem_switch(v2_manifest, state_file)
        assert gtk_ini.is_symlink() and os.readlink(gtk_ini) == str(v2_gtk)

        # 3c. Login Bash (.bash_profile -> .profile -> .bashrc) must export TMUX_TMPDIR.
        tmux_dir_out = subprocess.check_output(
            [
                "${lib.getExe pkgs.bash}",
                "-lc",
                'printf "%s\\n" "''${TMUX_TMPDIR:-UNSET}"',
            ],
            env={
                "HOME": str(fake_home),
                "PATH": "${lib.makeBinPath [ pkgs.coreutils ]}",
                "XDG_RUNTIME_DIR": "/run/user/4321",
                "TERM": "dumb",
            },
            text=True,
        ).strip()
        assert tmux_dir_out == "/run/user/4321", tmux_dir_out

        # 4. Exercise workstation zed-settings-sync (merged base + desktop + extensions).
        def run_unit_script(unit_path: str):
            text = Path(unit_path).read_text(encoding="utf-8")
            m = re.search(r"^ExecStart=(.+)$", text, re.MULTILINE)
            assert m, text
            src = Path(m.group(1).strip()).read_text(encoding="utf-8")
            script = root / f"run-{Path(unit_path).stem}"
            script.write_text(src.replace("/home/jungblee", str(fake_home)), encoding="utf-8")
            script.chmod(0o700)
            return script

        zed_harness = run_unit_script(zed_unit_path)
        zed_file = fake_home / ".config/zed/settings.json"
        zed_file.parent.mkdir(parents=True, exist_ok=True)
        zed_file.write_text('{\n  // local comment\n  "keep_me": 42,\n}\n', encoding="utf-8")
        subprocess.run([str(zed_harness)], check=True, timeout=10)
        zed_merged = json.loads(zed_file.read_text(encoding="utf-8"))
        assert zed_merged["keep_me"] == 42
        assert zed_merged["helix_mode"] is True
        assert zed_merged["buffer_font_family"] == "Sarasa Term J"
        assert zed_merged["auto_install_extensions"] == {"nix": True, "custom-code-folding-lsp": True}
        assert zed_merged["lsp"]["ty"]["settings"]["diagnosticMode"] == "workspace"

        # 5. Exercise obsidian-settings-sync (preserves user vaults, refuses symlinks).
        obs_harness = run_unit_script(obsidian_unit_path)
        obs_file = fake_home / ".config/obsidian/obsidian.json"
        obs_file.parent.mkdir(parents=True, exist_ok=True)
        obs_file.write_text(json.dumps({"vaults": {"abc": {"path": "/notes"}}}), encoding="utf-8")
        subprocess.run([str(obs_harness)], check=True, timeout=10)
        obs_merged = json.loads(obs_file.read_text(encoding="utf-8"))
        assert obs_merged["vaults"] == {"abc": {"path": "/notes"}}
        assert obs_merged["cli"] is True and obs_merged["updateDisabled"] is True

        obs_file.unlink()
        other = root / "other.json"
        other.write_text("{}", encoding="utf-8")
        obs_file.symlink_to(other)
        obs_refused = subprocess.run([str(obs_harness)], capture_output=True, text=True, timeout=10)
        assert obs_refused.returncode != 0 and "refusing to overwrite symlink" in obs_refused.stderr
    PY
    touch "$out"
  ''
