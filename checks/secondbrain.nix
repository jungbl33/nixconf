{
  lib,
  orion,
  pkgs,
}:
let
  orionHome = orion.config.home-manager.users.jungblee;
  orionCodexPackage = lib.findFirst (
    p: (lib.getName p) == "codex"
  ) (throw "Orion does not install Codex.") orionHome.home.packages;
  orionCodexBin = lib.getExe orionCodexPackage;
  t3CodexConfig = orionHome.home.file.".local/state/codex/t3-orion/config.toml".source;
  maintenanceCodexProfile =
    orionHome.home.file.".local/state/codex/t3-orion/secondbrain-maintenance.config.toml".source;
  obsidianSyncVaultPath = "/home/jungblee/Projects/SecondBrain";
  obsidianSyncExecutable = "/home/jungblee/.local/bin/ob";
  obsidianSyncAuthToken = "/home/jungblee/.config/obsidian-headless/auth_token";
  obsidianSyncNodeExecutable = lib.getExe orion.pkgs.nodejs_22;
  obsidianSyncUnit = orionHome.xdg.configFile."systemd/user/obsidian-sync.service".source;
  secondbrainMaintenanceUnit =
    orionHome.xdg.configFile."systemd/user/secondbrain-maintenance.service".source;
  secondbrainMaintenanceTimer =
    orionHome.xdg.configFile."systemd/user/secondbrain-maintenance.timer".source;
in
{
  obsidian-sync-unit-contract =
    if !orion.config.users.users.jungblee.linger then
      throw "The Orion Obsidian Sync lifecycle requires Jungblee's lingering user manager."
    else
      pkgs.runCommand "obsidian-sync-unit-contract" { } ''
        unit=${lib.escapeShellArg (toString obsidianSyncUnit)}
        for expected in \
          ${lib.escapeShellArg "WantedBy=default.target"} \
          ${lib.escapeShellArg "ConditionFileIsExecutable=${obsidianSyncExecutable}"} \
          ${lib.escapeShellArg "ConditionPathIsDirectory=${obsidianSyncVaultPath}"} \
          ${lib.escapeShellArg "ConditionPathExists=${obsidianSyncAuthToken}"} \
          ${lib.escapeShellArg "ExecStart=${obsidianSyncNodeExecutable} ${obsidianSyncExecutable} sync --path ${obsidianSyncVaultPath} --continuous"} \
          ${lib.escapeShellArg "WorkingDirectory=${obsidianSyncVaultPath}"} \
          ${lib.escapeShellArg "Restart=always"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$unit"; then
            echo "generated Obsidian Sync unit is missing: $expected" >&2
            exit 1
          fi
        done

        touch "$out"
      '';

  secondbrain-maintenance-unit-contract =
    pkgs.runCommand "secondbrain-maintenance-unit-contract" { }
      ''
        service=${lib.escapeShellArg (toString secondbrainMaintenanceUnit)}
        timer=${lib.escapeShellArg (toString secondbrainMaintenanceTimer)}

        for expected in \
          ${lib.escapeShellArg "ConditionFileIsExecutable=/home/jungblee/Projects/SecondBrain/secondbrain"} \
          ${lib.escapeShellArg "ConditionPathIsDirectory=/home/jungblee/Projects/SecondBrain"} \
          ${lib.escapeShellArg "ConditionPathIsDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
          ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/auth.json"} \
          ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/config.toml"} \
          ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/secondbrain-maintenance.config.toml"} \
          ${lib.escapeShellArg "WorkingDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
          ${lib.escapeShellArg "Type=oneshot"} \
          ${lib.escapeShellArg "KillMode=control-group"} \
          ${lib.escapeShellArg "UMask=0077"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$service"; then
            echo "generated SecondBrain maintenance service is missing: $expected" >&2
            exit 1
          fi
        done

        for expected in \
          ${lib.escapeShellArg "WantedBy=timers.target"} \
          ${lib.escapeShellArg "Persistent=true"} \
          ${lib.escapeShellArg "Unit=secondbrain-maintenance.service"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$timer"; then
            echo "generated SecondBrain maintenance timer is missing: $expected" >&2
            exit 1
          fi
        done

        runner="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$service")"
        if ! test -x "$runner"; then
          echo "maintenance service does not reference one executable runner" >&2
          exit 1
        fi

        ${lib.getExe orion.pkgs.python3} - \
          "$runner" \
          ${lib.escapeShellArg (toString t3CodexConfig)} \
          ${lib.escapeShellArg (toString maintenanceCodexProfile)} \
          ${lib.escapeShellArg orionCodexBin} \
          ${lib.escapeShellArg (lib.getExe pkgs.git)} \
          ${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} <<'PY'
        import json
        import os
        import re
        import subprocess
        import sys
        import tempfile
        import tomllib
        from pathlib import Path

        runner_path, base_cfg, profile_cfg, codex_bin, git_bin, python_exe = sys.argv[1:]

        # 1. Validate the generated maintenance Codex profile TOML structurally.
        profile = tomllib.loads(Path(profile_cfg).read_text(encoding="utf-8"))
        assert profile["approval_policy"] == "never", profile
        mcp = profile["mcp_servers"]["secondbrain"]
        assert mcp["required"] is True, mcp
        assert mcp["command"] == "/home/jungblee/Projects/SecondBrain/secondbrain", mcp
        assert mcp["args"] == [
            "mcp",
            "--vault-root", "/home/jungblee/Projects/SecondBrain",
            "--state-root", "/home/jungblee/.local/state/secondbrain/orion-v1",
            "--profile", "foreground",
        ], mcp
        assert mcp["default_tools_approval_mode"] == "approve", mcp
        assert isinstance(mcp.get("enabled_tools"), list) and len(mcp["enabled_tools"]) > 0, mcp
        assert "secondbrain_mutation_apply" not in mcp["enabled_tools"], mcp

        # 2. Verify the real pinned Codex binary loads and strict-validates the layered profile.
        with tempfile.TemporaryDirectory(prefix="secondbrain-codex-profile-") as tmp:
            root = Path(tmp)
            fake_home = root / "home"
            codex_home = root / "codex"
            work = root / "work"
            fake_home.mkdir(mode=0o700)
            codex_home.mkdir(mode=0o700)
            work.mkdir(mode=0o700)
            (codex_home / "config.toml").symlink_to(base_cfg)
            (codex_home / "secondbrain-maintenance.config.toml").symlink_to(profile_cfg)

            env = {
                "PATH": os.environ.get("PATH", ""),
                "HOME": str(fake_home),
                "CODEX_HOME": str(codex_home),
            }
            layered = json.loads(
                subprocess.check_output(
                    [codex_bin, "-p", "secondbrain-maintenance", "mcp", "get", "secondbrain", "--json"],
                    env=env,
                    text=True,
                )
            )
            assert layered["transport"]["command"] == mcp["command"], layered
            assert layered["transport"]["args"] == mcp["args"], layered
            assert layered["enabled_tools"] == mcp["enabled_tools"], layered

            strict = subprocess.run(
                [
                    codex_bin,
                    "--strict-config",
                    "-p", "secondbrain-maintenance",
                    "exec",
                    "--ephemeral",
                    "--skip-git-repo-check",
                    "-C", str(work),
                    "-s", "read-only",
                    "preflight",
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            combined = strict.stdout + strict.stderr
            assert "Error loading config.toml" not in combined, combined
            assert "required MCP servers failed to initialize: secondbrain" in combined, combined

        # 3. Exercise the generated maintenance runner behaviorally against stubs.
        runner_text = Path(runner_path).read_text(encoding="utf-8")
        pinned_blobs = re.findall(r"check_blob\s+'?([^\s']+)'?\s+'?([0-9a-f]{40})'?", runner_text)
        assert any(rel == "Extras/SecondBrain/maintenance-prompt.md" for rel, _ in pinned_blobs), (
            "maintenance prompt must be pinned with a 40-hex SHA-1 blob check"
        )
        assert codex_bin in runner_text, "runner must invoke the pinned Codex binary"

        with tempfile.TemporaryDirectory(prefix="secondbrain-runner-test-") as tmp:
            root = Path(tmp)
            vault = root / "vault"
            state = root / "state"
            codex_home = root / "codex"
            workspace = root / "workspace"
            xdg_runtime = root / "runtime"
            for d in (vault, state, codex_home, workspace, xdg_runtime):
                d.mkdir(parents=True, mode=0o700)

            prompt_rel = "Extras/SecondBrain/maintenance-prompt.md"
            prompt_content = (
                "cid=@@CONVERSATION_ID@@ audit=@@AUDIT_ID@@ ws=@@WORKSPACE@@ "
                "now=@@NOW@@ since=@@SINCE@@"
            )
            harness_text = runner_text
            for rel, old_sha in pinned_blobs:
                target = vault / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                if rel == "secondbrain":
                    target.write_text(
                        f"#!{python_exe}\n"
                        "import json, os, sys\n"
                        "req = json.loads(sys.stdin.read())\n"
                        "mode = os.environ['SB_MODE']\n"
                        "if mode == 'existing-reconciled':\n"
                        "    print(json.dumps({'ok': True, 'result': {'state': 'reconciled'}}))\n"
                        "elif mode == 'fresh-reconciled':\n"
                        "    if req['request_id'].startswith('maintenance-preflight-'):\n"
                        "        print(json.dumps({'ok': False, 'error': {'code': 'CONVERSATION_NOT_FOUND', 'message': 'not found'}}))\n"
                        "        sys.exit(3)\n"
                        "    print(json.dumps({'ok': True, 'result': {'state': 'reconciled'}}))\n"
                        "elif mode == 'mismatch-pending':\n"
                        "    if req['request_id'].startswith('maintenance-preflight-'):\n"
                        "        print(json.dumps({'ok': False, 'error': {'code': 'CONVERSATION_NOT_FOUND', 'message': 'not found'}}))\n"
                        "        sys.exit(3)\n"
                        "    print(json.dumps({'ok': True, 'result': {'state': 'pending'}}))\n"
                        "elif mode == 'preflight-error':\n"
                        "    print(json.dumps({'ok': False, 'error': {'code': 'INTERNAL_ERROR', 'message': 'locked'}}))\n"
                        "    sys.exit(70)\n"
                        "else:\n"
                        "    sys.exit(2)\n",
                        encoding="utf-8",
                    )
                    os.chmod(target, 0o700)
                elif rel == prompt_rel:
                    target.write_text(prompt_content, encoding="utf-8")
                else:
                    target.write_text(f"fixture:{rel}\n", encoding="utf-8")
                actual_sha = subprocess.check_output(
                    [git_bin, "hash-object", str(target)], text=True
                ).strip()
                harness_text = harness_text.replace(old_sha, actual_sha)

            stub_codex = root / "codex-stub"
            stub_codex.write_text(
                f"#!{python_exe}\n"
                "import json, os, sys\n"
                "from pathlib import Path\n"
                "argv = sys.argv[1:]\n"
                "Path(os.environ['CODEX_CAPTURE']).write_text("
                "json.dumps({'env': dict(os.environ), 'argv': argv}), encoding='utf-8')\n"
                "out_idx = argv.index('--output-last-message') + 1\n"
                "Path(argv[out_idx]).write_text("
                "json.dumps({'status': 'ok', 'receipt_state': 'reconciled', 'summary': 'ok'}), encoding='utf-8')\n",
                encoding="utf-8",
            )
            os.chmod(stub_codex, 0o700)

            home_dir = root / "home"
            home_dir.mkdir(parents=True, mode=0o700)
            for old, new in [
                (codex_bin, str(stub_codex)),
                ("/home/jungblee/Projects/SecondBrain", str(vault)),
                ("/home/jungblee/.local/state/secondbrain/orion-v1", str(state)),
                ("/home/jungblee/.local/state/codex/t3-orion", str(codex_home)),
                ("/home/jungblee/.local/share/t3code/workspaces/conversation", str(workspace)),
                ("/home/jungblee", str(home_dir)),
            ]:
                assert old in harness_text, f"runner missing expected path: {old}"
                harness_text = harness_text.replace(old, new)

            harness = root / "secondbrain-maintenance"
            harness.write_text(harness_text, encoding="utf-8")
            os.chmod(harness, 0o700)

            profile_link = codex_home / "secondbrain-maintenance.config.toml"
            profile_link.symlink_to(profile_cfg)
            codex_capture = root / "codex-capture.json"

            def run_harness(mode: str) -> subprocess.CompletedProcess[str]:
                codex_capture.unlink(missing_ok=True)
                env = {
                    "PATH": os.environ.get("PATH", ""),
                    "XDG_RUNTIME_DIR": str(xdg_runtime),
                    "SB_MODE": mode,
                    "CODEX_CAPTURE": str(codex_capture),
                }
                return subprocess.run([str(harness)], env=env, capture_output=True, text=True)

            # A. Missing profile fails closed before invoking Codex.
            profile_link.unlink()
            res = run_harness("fresh-reconciled")
            assert res.returncode != 0 and not codex_capture.exists(), res.stderr
            profile_link.symlink_to(profile_cfg)

            # B. Tampered prompt blob fails closed with diagnostic stderr before invoking Codex.
            (vault / prompt_rel).write_text("tampered prompt", encoding="utf-8")
            res = run_harness("fresh-reconciled")
            assert res.returncode != 0 and not codex_capture.exists(), res.stderr
            assert prompt_rel in res.stderr and "SHA-1 mismatch" in res.stderr, res.stderr
            (vault / prompt_rel).write_text(prompt_content, encoding="utf-8")

            # B2. Operational preflight failure (non-CONVERSATION_NOT_FOUND) fails closed without Codex.
            res = run_harness("preflight-error")
            assert res.returncode == 70 and not codex_capture.exists(), res.stderr

            # C. Existing reconciled receipt short-circuits without invoking Codex.
            res = run_harness("existing-reconciled")
            assert res.returncode == 0 and not codex_capture.exists(), res.stderr
            out_existing = json.loads(res.stdout)
            assert out_existing["status"] == "ok" and out_existing["receipt_state"] == "reconciled"

            # D. Fresh run invokes Codex with -p secondbrain-maintenance and read-only ephemeral exec.
            res = run_harness("fresh-reconciled")
            assert res.returncode == 0, res.stderr
            out_fresh = json.loads(res.stdout)
            assert out_fresh == {"status": "ok", "receipt_state": "reconciled", "summary": "ok"}
            captured = json.loads(codex_capture.read_text(encoding="utf-8"))
            cenv, argv = captured["env"], captured["argv"]
            assert cenv["HOME"] == str(home_dir)
            assert cenv["CODEX_HOME"] == str(codex_home)
            assert "--strict-config" in argv, argv
            assert argv[argv.index("-p") + 1] == "secondbrain-maintenance", argv
            assert "exec" in argv and "--ephemeral" in argv, argv
            assert argv[argv.index("-C") + 1] == str(workspace), argv
            assert argv[argv.index("-s") + 1] == "read-only", argv
            assert "--output-schema" in argv and "--output-last-message" in argv, argv
            rendered_prompt = argv[-1]
            assert "@@" not in rendered_prompt and str(workspace) in rendered_prompt, rendered_prompt

            # E. Mismatched post-run receipt state fails closed.
            res = run_harness("mismatch-pending")
            assert res.returncode != 0, "mismatched receipt state must fail"
        PY

        touch "$out"
      '';

}
