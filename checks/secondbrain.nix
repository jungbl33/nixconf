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
          ${lib.escapeShellArg "StandardOutput=null"} \
          ${lib.escapeShellArg "StandardError=journal"} \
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

        ${lib.getExe orion.pkgs.python3} ${./verify-codex-profile.py} \
          --base-cfg ${lib.escapeShellArg (toString t3CodexConfig)} \
          --profile-cfg ${lib.escapeShellArg (toString maintenanceCodexProfile)} \
          --profile-name secondbrain-maintenance \
          --codex-bin ${lib.escapeShellArg orionCodexBin} \
          --expected-command /home/jungblee/Projects/SecondBrain/secondbrain \
          --expected-args-json ${
            lib.escapeShellArg (
              builtins.toJSON [
                "mcp"
                "--vault-root"
                "/home/jungblee/Projects/SecondBrain"
                "--state-root"
                "/home/jungblee/.local/state/secondbrain/orion-v1"
                "--profile"
                "foreground"
              ]
            )
          } \
          --expected-approval-policy never \
          --expected-default-approval-mode approve \
          --forbidden-tools-json ${lib.escapeShellArg (builtins.toJSON [ "secondbrain_mutation_apply" ])}

        ${lib.getExe orion.pkgs.python3} - \
          "$runner" \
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
        from pathlib import Path

        runner_path, profile_cfg, codex_bin, git_bin, python_exe = sys.argv[1:]

        # Exercise the generated maintenance runner behaviorally against stubs.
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
                        "print('SECRET child stderr', file=sys.stderr)\n"
                        "cid = req['arguments']['conversation_id']\n"
                        "preflight = req['request_id'].startswith('maintenance-preflight-')\n"
                        "body = dict(schema='secondbrain.response.v1', operation=req['operation'],\n"
                        "            request_id=req['request_id'], ok=True, exit_code=0, error=None,\n"
                        "            result=dict(state='reconciled', conversation_id=cid, summary='SECRET'))\n"
                        "if preflight and (mode in ('fresh-reconciled', 'mismatch-pending') or mode.startswith('post-') or mode.startswith('missing-')):\n"
                        "    body.update(ok=False, exit_code=3, result=None, error=dict(code='CONVERSATION_NOT_FOUND',\n"
                        "                message='conversation receipt does not exist: ' + cid))\n"
                        "    if mode == 'missing-wrong-conversation': body['error']['message'] += 'SECRET'\n"
                        "    if mode == 'missing-multi': print(json.dumps(body))\n"
                        "elif mode == 'mismatch-pending': body['result']['state'] = 'pending'\n"
                        "elif mode == 'preflight-error':\n"
                        "    body.update(ok=False, exit_code=70, result=None, error=dict(code='INTERNAL_ERROR', message='SECRET'))\n"
                        "elif mode == 'unexpected-state': body['result']['state'] = 'SECRET'\n"
                        "elif mode == 'ok-false-preflight': body['ok'] = False\n"
                        "elif mode.endswith('wrong-request'): body['request_id'] = 'SECRET'\n"
                        "elif mode.endswith('wrong-conversation'): body['result']['conversation_id'] = 'SECRET'\n"
                        "elif mode.endswith('wrong-operation'): body['operation'] = 'SECRET'\n"
                        "elif mode.endswith('multi'): print(json.dumps(body))\n"
                        "elif mode.endswith('malformed'): print('SECRET')\n"
                        "print(json.dumps(body))\n"
                        "sys.exit(body['exit_code'])\n",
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
                "print('SECRET model stdout')\n"
                "print('SECRET model stderr', file=sys.stderr)\n"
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
                result = subprocess.run([str(harness)], env=env, capture_output=True, text=True)
                assert "SECRET" not in result.stderr + result.stdout, mode
                return result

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

            # B3. Unexpected receipt state or ok!=true in exit-0 preflight fails closed without Codex.
            res = run_harness("unexpected-state")
            assert res.returncode != 0 and not codex_capture.exists(), res.stderr
            assert "unexpected receipt state" in res.stderr, res.stderr
            res = run_harness("ok-false-preflight")
            assert res.returncode != 0 and not codex_capture.exists(), res.stderr

            # Both reads must prove that exactly one reply belongs to this request.
            for failure in ("multi", "wrong-request", "wrong-operation", "wrong-conversation", "malformed"):
                res = run_harness(failure)
                assert res.returncode != 0 and not codex_capture.exists(), failure
                res = run_harness("post-" + failure)
                assert res.returncode != 0 and codex_capture.exists(), failure
            for failure in ("missing-wrong-conversation", "missing-multi"):
                res = run_harness(failure)
                assert res.returncode != 0 and not codex_capture.exists(), failure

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

        # Exercise Orion setup failure paths with only fixture commands and files.
        export PATH=${pkgs.jq}/bin:$PATH
        export USER_NAME=test HOME_DIR="$PWD" AUTH_TOKEN="$PWD/test-auth" VAULT_PATH="$PWD/vault"
        export OB_BIN="$PWD/ob" T3_BIN=fixture_t3 T3_STATE="$PWD/t3" LISTEN_PORT=39773
        echo fixture > "$AUTH_TOKEN"
        cat > "$OB_BIN" <<'OB'
        #!${pkgs.runtimeShell}
        echo "$1" >> calls
        case "$1" in
          sync-status) exit "$STATUS_RC" ;;
          sync-list-remote|sync-setup) exit 0 ;;
          *) exit 99 ;;
        esac
        OB
        chmod +x "$OB_BIN"
        cat > setup-test <<'SETUP'
        set -euo pipefail
        id() { echo 1000; }
        systemctl() {
          echo "$2" >> calls
          if [[ "$2" == "$FAIL_STEP" ]]; then return 17; fi
        }
        fixture_t3() { [[ "$1 $2" == "connect status" ]] && return 19; }
        op() {
          case "$1 $2" in
            "account add") touch enrolled ;;
            "account list")
              if [[ -f enrolled ]]; then
                printf '[{"shorthand":"%s"}]\n' "$SHORTHAND"
              else
                echo '[]'
              fi ;;
            *) return 99 ;;
          esac
        }
        script="$1"
        shift
        source "$script"
        SETUP
        export FAIL_STEP=none
        sync_setup=${../hosts/orion/secondbrain/host-setup-obsidian-sync.sh}
        for error in 1 2 70; do
          : > calls
          rc=0
          STATUS_RC="$error" bash setup-test "$sync_setup" </dev/null || rc=$?
          test "$rc" -eq "$error"
          test "$(cat calls)" = sync-status
        done
        STATUS_RC=3 bash setup-test "$sync_setup" <<< remote
        grep -qx sync-setup calls
        for step in cat reset-failed restart status; do
          : > calls
          rc=0
          FAIL_STEP="$step" STATUS_RC=0 bash setup-test "$sync_setup" || rc=$?
          test "$rc" -eq 17
          if grep -qx sync-setup calls; then exit 1; fi
        done
        op_setup=${../hosts/orion/host-setup-onepassword.sh}
        rc=0
        SHORTHAND=other bash setup-test "$op_setup" || rc=$?
        test "$rc" -eq 1
        test -f enrolled
        rm enrolled
        SHORTHAND=my bash setup-test "$op_setup"
        rc=0
        bash setup-test ${../hosts/orion/t3/host-setup-t3-pair.sh} --status || rc=$?
        test "$rc" -eq 19

        touch "$out"
      '';

}
