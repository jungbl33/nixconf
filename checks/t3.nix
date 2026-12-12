{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  orionHome = orion.config.home-manager.users.jungblee;
  orionT3CodePackage = lib.findFirst (
    package: lib.getName package == "t3code"
  ) (throw "Orion does not install the pinned T3 Code package.") orionHome.home.packages;

  findHostT3Exe =
    pkgName: host:
    let
      pkg = lib.findFirst (
        p: (lib.getName p) == pkgName
      ) null host.config.home-manager.users.jungblee.home.packages;
    in
    if pkg == null then
      throw "${host.config.networking.hostName} is missing ${pkgName}."
    else
      lib.getExe pkg;

  activityCaptureSrc = ../hosts/orion/activity-capture;
in
{
  t3code-unit-contract =
    let
      t3CodeUnit = orionHome.xdg.configFile."systemd/user/t3code.service".source;
      t3CodeExecutable = lib.getExe orionT3CodePackage;
      t3PairExecutable = findHostT3Exe "t3-orion-pair" orion;
    in
    if
      lib.sort builtins.lessThan (map lib.getName orionT3CodePackage.providerPackages) != [
        "antigravity-cli"
        "claude-code"
        "codex"
      ]
    then
      throw "The Orion T3 package wrapper must include exactly one each of Codex, Antigravity CLI, and Claude Code."
    else
      pkgs.runCommand "t3code-unit-contract" { } ''
          unit=${lib.escapeShellArg (toString t3CodeUnit)}
        runner="$(
          ${lib.getExe orion.pkgs.python3} - "$unit" <<'PY'
        import sys
        from collections import defaultdict
        from pathlib import Path

        sections: dict[str, dict[str, list[str]]] = defaultdict(lambda: defaultdict(list))
        current: str | None = None
        for raw_line in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if not line or line.startswith(("#", ";")):
                continue
            if line.startswith("[") and line.endswith("]"):
                current = line[1:-1]
                continue
            assert current is not None and "=" in line, line
            key, value = line.split("=", 1)
            sections[current][key.strip()].append(value.strip())

        def one(section: str, key: str) -> str:
            values = sections[section].get(key, [])
            assert len(values) == 1, f"expected 1 [{section}] {key}=, got {values!r}"
            return values[0]

        def parse_bool(raw: str) -> bool:
            low = raw.lower()
            if low in {"true", "yes", "on", "1"}:
                return True
            if low in {"false", "no", "off", "0"}:
                return False
            raise AssertionError(f"invalid systemd boolean: {raw!r}")

        graphical = "graphical-session.target"
        assert one("Install", "WantedBy").split() == [graphical]
        assert graphical in one("Unit", "PartOf").split()
        assert one("Unit", "ConditionEnvironment") == "DISPLAY"
        assert one("Unit", "ConditionFileIsExecutable") == "/home/jungblee/Projects/SecondBrain/secondbrain"
        assert one("Unit", "ConditionPathExists") == "/home/jungblee/.codex/auth.json"
        assert one("Service", "WorkingDirectory") == "/home/jungblee/.local/share/t3code/workspaces/conversation"
        assert one("Service", "Restart") == "always"
        assert one("Service", "RestartPreventExitStatus").split() == ["78"]
        assert int(one("Unit", "StartLimitBurst")) > 0
        assert 0 < float(one("Unit", "StartLimitIntervalSec").removesuffix("s")) < float("inf")
        assert 0 < float(one("Service", "RestartSec").removesuffix("s")) < float("inf")
        assert one("Service", "KillMode") == "mixed"
        assert 0 < float(one("Service", "TimeoutStopSec").removesuffix("s")) < float("inf")
        assert int(one("Service", "UMask"), 8) == 0o077
        assert parse_bool(one("Service", "NoNewPrivileges"))
        assert parse_bool(one("Service", "RestrictSUIDSGID"))

        # These flags imply user namespaces for per-user units. OpenSSH must
        # still observe the root-owned NixOS configuration as UID 0.
        for option in (
            "PrivateTmp", "PrivateUsers", "ProtectControlGroups", "ProtectKernelLogs",
            "ProtectKernelModules", "ProtectKernelTunables",
        ):
            for val in sections["Service"].get(option, []):
                assert not parse_bool(val), f"{option} creates an incompatible user namespace"
        print(one("Service", "ExecStart"))
        PY
        )"
        if ! test -x "$runner"; then
          echo "generated T3 unit does not reference one executable runner" >&2
          exit 1
        fi

        # Execute patched copies of t3-orion and t3-orion-pair against stubs instead of
        # grepping internal export lines or flag formatting.
        runner_shell="$(
          ${lib.getExe orion.pkgs.python3} - \
            "$runner" \
            ${lib.escapeShellArg (lib.getExe' orionT3CodePackage.desktop "t3code-desktop")} \
            ${lib.escapeShellArg pkgs.runtimeShell} \
            ${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} <<'PY'
        import json
        import os
        import re
        import shutil
        import subprocess
        import sys
        import tempfile
        from pathlib import Path

        runner_src, old_desktop, runtime_shell, python_exe = sys.argv[1:]
        runner_text = Path(runner_src).read_text(encoding="utf-8")
        wait_matches = sorted(set(re.findall(r"/nix/store/[^\s'\"\\]+/bin/t3-orion-wait-for-keyring", runner_text)))
        assert len(wait_matches) == 1, f"expected 1 wait-for-keyring path in runner, got {wait_matches!r}"
        old_wait = wait_matches[0]
        assert os.access(old_wait, os.X_OK), f"wait-for-keyring is not executable: {old_wait}"
        assert old_desktop in runner_text, "runner desktop binary path drifted"

        with tempfile.TemporaryDirectory(prefix="t3-runner-test-") as tmp:
            root = Path(tmp)
            stub_wait = root / "wait-for-keyring"
            stub_desktop = root / "t3code-desktop"
            harness = root / "t3-orion"
            capture_path = root / "capture.json"

            stub_wait.write_text(
                f"#!{runtime_shell}\n"
                "exit \"''${T3_WAIT_RC:-0}\"\n",
                encoding="utf-8",
            )
            stub_desktop.write_text(
                f"#!{python_exe}\n"
                "import json, os, sys\n"
                "from pathlib import Path\n"
                "Path(os.environ['T3_RUNNER_CAPTURE']).write_text("
                "json.dumps({'env': dict(os.environ), 'argv': sys.argv[1:]}), encoding='utf-8')\n",
                encoding="utf-8",
            )
            harness.write_text(
                runner_text.replace(old_wait, str(stub_wait)).replace(old_desktop, str(stub_desktop)),
                encoding="utf-8",
            )
            for p in (stub_wait, stub_desktop, harness):
                os.chmod(p, 0o700)

            env = os.environ.copy()
            env["T3_RUNNER_CAPTURE"] = str(capture_path)
            for expected_rc in (1, 78):
                env["T3_WAIT_RC"] = str(expected_rc)
                failed = subprocess.run([str(harness)], env=env)
                assert failed.returncode == expected_rc, (
                    f"expected keyring exit {expected_rc} to propagate, got {failed.returncode}"
                )
                assert not capture_path.exists()

            env["T3_WAIT_RC"] = "0"
            subprocess.run([str(harness)], check=True, env=env)
            captured = json.loads(capture_path.read_text(encoding="utf-8"))
            cenv = captured["env"]
            argv = captured["argv"]

            assert cenv["CODEX_HOME"] == "/home/jungblee/.local/state/codex/t3-orion"
            assert cenv["T3CODE_HOME"] == "/home/jungblee/.local/state/t3code/orion"
            assert cenv["T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD"] == "false"
            assert cenv["SSH_AUTH_SOCK"] == "/home/jungblee/.ssh/auth_sock"
            assert cenv["T3CODE_SERVER_BROWSER_SANDBOX"] == "1"
            assert cenv["T3CODE_PORT"] == "39773"
            assert cenv["XDG_CONFIG_HOME"] == "/home/jungblee/.config"
            assert Path(cenv["NIX_LD"]).exists()
            assert cenv.get("NIX_LD_LIBRARY_PATH")
            assert Path(cenv["FONTCONFIG_FILE"]).exists()
            assert shutil.which("tailscale", path=cenv["PATH"]) is not None
            assert "--password-store=gnome-libsecret" in argv
            assert "--no-sandbox" not in argv and "--password-store=basic" not in argv
            print(cenv["SHELL"])
        PY
        )"

        # Worktree setup sends POSIX syntax to an interactive PTY. A user's
        # .bashrc may exec Nushell; the T3-only shell must bypass that startup
        # while preserving command failures for the setup completion sentinel.
        test -x "$runner_shell"
        mkdir shell-home
        printf 'exit 93\n' > shell-home/.bashrc
        HOME="$PWD/shell-home" "$runner_shell" -ic 'exit 0' 2>/dev/null
        shell_status=0
        "$runner_shell" -c 'exit 7' || shell_status=$?
        test "$shell_status" -eq 7

        pair=${lib.escapeShellArg t3PairExecutable}
        if ! test -x "$pair"; then
          echo "the Orion T3 pairing helper is not executable" >&2
          exit 1
        fi
        ${lib.getExe orion.pkgs.python3} - \
          "$pair" \
          ${lib.escapeShellArg t3CodeExecutable} \
          ${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} <<'PY'
        import json
        import os
        import subprocess
        import sys
        import tempfile
        from pathlib import Path

        pair_src, old_t3, python_exe = sys.argv[1:]
        pair_text = Path(pair_src).read_text(encoding="utf-8")
        assert old_t3 in pair_text, "pair helper t3 path drifted"

        with tempfile.TemporaryDirectory(prefix="t3-pair-test-") as tmp:
            root = Path(tmp)
            stub_t3 = root / "t3"
            harness = root / "t3-orion-pair"
            capture_path = root / "pair.json"

            stub_t3.write_text(
                f"#!{python_exe}\n"
                "import json, os, sys\n"
                "from pathlib import Path\n"
                "prev_umask = os.umask(0o077)\n"
                "os.umask(prev_umask)\n"
                "Path(os.environ['T3_PAIR_CAPTURE']).write_text("
                "json.dumps({'umask': prev_umask, 'argv': sys.argv[1:]}), encoding='utf-8')\n",
                encoding="utf-8",
            )
            harness.write_text(pair_text.replace(old_t3, str(stub_t3)), encoding="utf-8")
            os.chmod(stub_t3, 0o700)
            os.chmod(harness, 0o700)

            env = os.environ.copy()
            env["T3_PAIR_CAPTURE"] = str(capture_path)
            subprocess.run([str(harness), "--base-url", "http://127.0.0.1:39773"], check=True, env=env)
            captured = json.loads(capture_path.read_text(encoding="utf-8"))
            assert captured["umask"] == 0o077, f"expected umask 0077, got {oct(captured['umask'])}"
            assert captured["argv"] == [
                "--log-level", "warn",
                "auth", "pairing", "create",
                "--base-dir", "/home/jungblee/.local/state/t3code/orion",
                "--ttl", "15m",
                "--base-url", "http://127.0.0.1:39773",
            ]
        PY

        touch "$out"
      '';

  t3-orion-policy-contract =
    let
      t3CodeUnit = orionHome.xdg.configFile."systemd/user/t3code.service".source;
      t3CodeExecutable = lib.getExe orionT3CodePackage;
      t3CodexConfig = orionHome.home.file.".local/state/codex/t3-orion/config.toml".source;
      t3CodexAuthProjection = orionHome.home.file.".local/state/codex/t3-orion/auth.json".source;
    in
    pkgs.runCommand "t3-orion-policy-contract" { } ''
      unit=${lib.escapeShellArg (toString t3CodeUnit)}
      prepare="$(${pkgs.gnused}/bin/sed -n 's/^ExecStartPre=//p' "$unit" \
        | ${pkgs.gnugrep}/bin/grep -F -- '/bin/t3-orion-prepare-runtime')"
      if ! test -x "$prepare"; then
        echo "generated T3 unit does not reference its executable policy reconciler" >&2
        exit 1
      fi

      # Exercise the generated policy reconciler against temporary state and a
      # stubbed t3 CLI instead of grepping jq source syntax.
      mkdir -p prepare-test/state/userdata prepare-test/bin
      cat > prepare-test/bin/t3-stub <<'SH'
      #!/bin/sh
      printf '%s\n' "$@" >> "$T3_STUB_LOG"
      if [ -n "''${T3_STUB_EXISTS:-}" ]; then
        printf "An active project already exists for '/home/jungblee/.local/share/t3code/workspaces/conversation'.\n" >&2
        exit 1
      fi
      SH
      chmod +x prepare-test/bin/t3-stub
      substitute "$prepare" "$PWD/prepare-test/prepare-harness" \
        --replace-fail \
          ${lib.escapeShellArg "/home/jungblee/.local/state/t3code/orion/userdata"} \
          "$PWD/prepare-test/state/userdata" \
        --replace-fail \
          ${lib.escapeShellArg t3CodeExecutable} \
          "$PWD/prepare-test/bin/t3-stub"
      chmod 700 "$PWD/prepare-test/prepare-harness"

      T3_STUB_LOG="$PWD/prepare-test/t3.log" "$PWD/prepare-test/prepare-harness"
      test "$(stat -c '%a' "$PWD/prepare-test/state/userdata/settings.json")" = "600"
      ${lib.getExe pkgs.jq} -e '
        .enableProviderUpdateChecks == false
        and (has("providers") | not)
        and .textGenerationModelSelection.instanceId == "codex"
        and ((.textGenerationModelSelection.model | type) == "string" and (.textGenerationModelSelection.model | length) > 0)
        and .providerInstances.codex.driver == "codex"
        and .providerInstances.codex.enabled == true
        and (.providerInstances.codex.config.binaryPath | startswith("/nix/store/"))
        and .providerInstances.codex.config.homePath == "/home/jungblee/.local/state/codex/t3-orion"
        and .providerInstances.codex.config.shadowHomePath == ""
        and .providerInstances.codex.config.launchArgs == "--strict-config"
        and .providerInstances.antigravity.driver == "antigravity"
        and .providerInstances.antigravity.enabled == true
        and (.providerInstances.antigravity.config.binaryPath | startswith("/nix/store/"))
        and .providerInstances.claudeAgent.driver == "claudeAgent"
        and .providerInstances.claudeAgent.enabled == true
        and (.providerInstances.claudeAgent.config.binaryPath | startswith("/nix/store/"))
      ' "$PWD/prepare-test/state/userdata/settings.json" >/dev/null
      ${pkgs.gnugrep}/bin/grep -Fqx -- "project" "$PWD/prepare-test/t3.log"
      ${pkgs.gnugrep}/bin/grep -Fqx -- "add" "$PWD/prepare-test/t3.log"
      ${pkgs.gnugrep}/bin/grep -Fqx -- "Conversation" "$PWD/prepare-test/t3.log"

      cat > "$PWD/prepare-test/state/userdata/settings.json" <<'JSON'
      {
        "projectSettingsFolded": true,
        "providers": { "codex": { "enabled": false } },
        "providerInstances": {
          "codex": { "driver": "codex", "displayName": "Codex", "enabled": false, "config": { "enabled": false } },
          "antigravity": { "driver": "antigravity", "displayName": "Antigravity", "enabled": false, "config": { "enabled": false } },
          "claudeAgent": { "driver": "claudeAgent", "displayName": "Claude", "enabled": false, "config": { "enabled": false } },
          "rogue": { "driver": "opencode", "enabled": true, "config": {} }
        }
      }
      JSON
      T3_STUB_LOG="$PWD/prepare-test/t3.log" T3_STUB_EXISTS=1 "$PWD/prepare-test/prepare-harness"
      ${lib.getExe pkgs.jq} -e '
        .projectSettingsFolded == true
        and (has("providers") | not)
        and .providerInstances.codex.displayName == "Codex"
        and .providerInstances.codex.enabled == true
        and (.providerInstances.codex.config | has("enabled") | not)
        and .providerInstances.antigravity.displayName == "Antigravity"
        and .providerInstances.antigravity.enabled == true
        and (.providerInstances.antigravity.config | has("enabled") | not)
        and .providerInstances.claudeAgent.displayName == "Claude"
        and .providerInstances.claudeAgent.enabled == true
        and (.providerInstances.claudeAgent.config | has("enabled") | not)
        and (.providerInstances | has("rogue") | not)
      ' "$PWD/prepare-test/state/userdata/settings.json" >/dev/null

      codex_config=${lib.escapeShellArg (toString t3CodexConfig)}
      ${lib.getExe orion.pkgs.python3} - "$codex_config" <<'PY'
      import sys
      import tomllib
      from pathlib import Path

      config = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
      assert config.pop("developer_instructions", "").strip(), "Codex must receive non-empty conversation instructions"
      assert config["approval_policy"] == "on-request"
      assert config["approvals_reviewer"] == "auto_review"
      assert config["check_for_update_on_startup"] is False
      assert isinstance(config.get("model"), str) and config["model"]
      assert isinstance(config.get("model_reasoning_effort"), str) and config["model_reasoning_effort"]
      assert config["sandbox_mode"] == "workspace-write"
      assert config["features"]["tool_call_mcp_elicitation"] is False
      workspace = "/home/jungblee/.local/share/t3code/workspaces/conversation"
      assert config["projects"][workspace]["trust_level"] == "trusted"

      mcp = config["mcp_servers"]["secondbrain"]
      assert mcp["command"] == "/home/jungblee/Projects/SecondBrain/secondbrain"
      assert mcp["default_tools_approval_mode"] == "approve"
      assert mcp["required"] is False
      assert mcp["args"] == [
          "mcp", "--vault-root", "/home/jungblee/Projects/SecondBrain",
          "--state-root", "/home/jungblee/.local/state/secondbrain/orion-v1",
          "--profile", "foreground",
      ], "foreground SecondBrain invocation drifted"
      assert isinstance(mcp.get("enabled_tools"), list) and len(mcp["enabled_tools"]) > 0, (
          "foreground SecondBrain MCP must expose an explicit tool allowlist"
      )
      PY

      auth_projection=${lib.escapeShellArg (toString t3CodexAuthProjection)}
      if ! test -L "$auth_projection"; then
        echo "T3 Codex authentication is not an out-of-store symlink" >&2
        exit 1
      fi
      if test "$(${pkgs.coreutils}/bin/readlink "$auth_projection")" != \
        ${lib.escapeShellArg "/home/jungblee/.codex/auth.json"}; then
        echo "T3 Codex authentication points at an unexpected owner" >&2
        exit 1
      fi

      touch "$out"
    '';

  # Inspects the built T3 client asset bundle without forcing a build during flake evaluation.
  t3-connect-client-contract = pkgs.runCommand "t3-connect-client-contract" { } ''
    ${lib.getExe pkgs.nodejs_24} ${./t3-client-config-test.mjs} \
      ${orionT3CodePackage.unwrapped}/libexec/t3code/apps/server/dist/client/assets
    touch "$out"
  '';

  t3-session-prepare-contract =
    let
      t3CodeUnit = orionHome.xdg.configFile."systemd/user/t3code.service".source;
    in
    pkgs.runCommand "t3-session-prepare-contract" { } ''
        unit=${lib.escapeShellArg (toString t3CodeUnit)}
        prepare="$(${pkgs.gnused}/bin/sed -n 's/^ExecStartPre=//p' "$unit" \
          | ${pkgs.gnugrep}/bin/grep -F -- '/bin/t3-orion-desktop-prepare')"
        if ! test -x "$prepare"; then
          echo "generated T3 unit does not reference its executable desktop prepare helper" >&2
          exit 1
        fi
        ${lib.getExe orion.pkgs.python3} - "$prepare" <<'PY'
      import json
      import os
      import socket
      import subprocess
      import sys
      import tempfile
      from pathlib import Path

      source_text = Path(sys.argv[1]).read_text(encoding="utf-8")
      old_dir = "/home/jungblee/.local/state/t3code/orion/userdata"
      assert old_dir in source_text and "sport = :39773" in source_text

      with tempfile.TemporaryDirectory(prefix="orion-session-prepare-") as directory, socket.socket() as listener:
          root = Path(directory)
          state = root / "state"
          listener.bind(("127.0.0.1", 0))
          listener.listen()
          port = listener.getsockname()[1]

          harness = root / "t3-orion-desktop-prepare"
          harness.write_text(
              source_text.replace(old_dir, str(state / "userdata")).replace(
                  "sport = :39773", f"sport = :{port}"
              ),
              encoding="utf-8",
          )
          os.chmod(harness, 0o700)

          def run() -> subprocess.CompletedProcess[str]:
              return subprocess.run([str(harness)], capture_output=True, text=True)

          occupied = run()
          assert occupied.returncode != 0, f"expected occupied port failure, got 0: {occupied.stderr}"
          assert not state.exists(), "occupied port must refuse before writing state"
          listener.close()

          settings = state / "userdata/desktop-settings.json"
          settings.parent.mkdir(parents=True, mode=0o700)
          settings.write_text('{"presentation":"keep","localEnvironmentEnabled":false}', encoding="utf-8")
          prepared = run()
          assert prepared.returncode == 0, f"expected prepare success, got rc={prepared.returncode}: {prepared.stderr}"
          value = json.loads(settings.read_text(encoding="utf-8"))
          assert value["presentation"] == "keep" and value["localEnvironmentEnabled"] is True
          assert value["linuxPasswordStore"] == "gnome-libsecret"
          assert value["serverExposureMode"] == "local-only"
          assert value["tailscaleServeEnabled"] is False
          assert settings.stat().st_mode & 0o777 == 0o600

          for content in ("fixture invalid JSON", "", '{}\n{"second": true}'):
              settings.write_text(content, encoding="utf-8")
              invalid = run()
              assert invalid.returncode != 0, f"accepted {content!r}: {invalid.stderr}"
              assert settings.read_text(encoding="utf-8") == content

          settings.unlink()
          target = root / "unrelated.json"
          target.write_text('{"unrelated":true}', encoding="utf-8")
          settings.symlink_to(target)
          symlinked = run()
          assert symlinked.returncode != 0, f"expected symlink failure, got 0: {symlinked.stderr}"
          assert settings.is_symlink() and target.read_text(encoding="utf-8") == '{"unrelated":true}'
      PY
      touch "$out"
    '';

  t3-activity-tests =
    let
      orionCodexPackage = lib.findFirst (
        p: (lib.getName p) == "codex"
      ) (throw "Orion does not install Codex.") orionHome.home.packages;
      orionCodexBin = lib.getExe orionCodexPackage;
      t3CodexConfig = orionHome.home.file.".local/state/codex/t3-orion/config.toml".source;
      secretaryCodexProfile =
        orionHome.home.file.".local/state/codex/t3-orion/weekly-secretary.config.toml".source;
      exportUnit = orionHome.xdg.configFile."systemd/user/t3-activity-export.service".source;
      captureUnit = orionHome.xdg.configFile."systemd/user/secondbrain-activity-capture.service".source;
      secretaryUnit = orionHome.xdg.configFile."systemd/user/secondbrain-weekly-secretary.service".source;
    in
    pkgs.runCommand "t3-activity-tests" { } ''
      export PYTHONDONTWRITEBYTECODE=1
      export T3_ACTIVITY_BRIDGE=${activityCaptureSrc}/t3-activity-bridge.py
      export T3_SQLITE_EVENT_EXPORTER=${activityCaptureSrc}/t3-sqlite-event-export.py
      export WEEKLY_SECRETARY=${activityCaptureSrc}/weekly-secretary.py
      ${lib.getExe pkgs.python3} -B ${./t3-activity-bridge-test.py}
      ${lib.getExe pkgs.python3} -B ${./t3-sqlite-event-export-test.py}
      ${lib.getExe pkgs.python3} -B ${./weekly-secretary-test.py}

      # Verify generated activity-capture systemd units build and reference executable wrappers.
      for unit_file in \
        ${lib.escapeShellArg "${exportUnit}"} \
        ${lib.escapeShellArg "${captureUnit}"} \
        ${lib.escapeShellArg "${secretaryUnit}"}; do
        exec_bin="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=\([^[:space:]]*\).*/\1/p' "$unit_file")"
        test -x "$exec_bin"
      done
      cond_bin="$(${pkgs.gnused}/bin/sed -n 's/^ExecCondition=\([^[:space:]]*\).*/\1/p' ${lib.escapeShellArg "${captureUnit}"})"
      test -x "$cond_bin"

      for expected in \
        ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/auth.json"} \
        ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/config.toml"} \
        ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/weekly-secretary.config.toml"}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" ${lib.escapeShellArg (toString secretaryUnit)}; then
          echo "generated weekly-secretary service is missing: $expected" >&2
          exit 1
        fi
      done

      ${lib.getExe orion.pkgs.python3} ${./verify-codex-profile.py} \
        --base-cfg ${lib.escapeShellArg (toString t3CodexConfig)} \
        --profile-cfg ${lib.escapeShellArg (toString secretaryCodexProfile)} \
        --profile-name weekly-secretary \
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
              "synthesizer"
            ]
          )
        } \
        --expected-approval-policy never \
        --expected-reasoning-effort high \
        --expected-tools-json ${
          lib.escapeShellArg (
            builtins.toJSON [
              "secondbrain_context"
              "secondbrain_activity_get"
              "secondbrain_activity_synthesis_apply"
            ]
          )
        }

      touch "$out"
    '';

  t3-workstation-contract =
    let
      allHosts = {
        inherit
          neumann
          orion
          torvalds
          turing
          ;
      };
      workstationHosts = {
        inherit
          neumann
          torvalds
          turing
          ;
      };
      hasPkgName = name: packages: builtins.any (p: (lib.getName p) == name) packages;
      fleetT3Failures = lib.concatLists (
        lib.mapAttrsToList (
          name: host:
          let
            pkgsList = host.config.home-manager.users.jungblee.home.packages;
            t3OutPkg = lib.findFirst (
              p: (lib.getName p) == "t3code" && (p.outputName or "out") == "out"
            ) null pkgsList;
          in
          lib.optional (!hasPkgName "codex" pkgsList) "${name}-codex-missing"
          ++ lib.optional (!hasPkgName "antigravity-cli" pkgsList) "${name}-antigravity-cli-missing"
          ++ lib.optional (!hasPkgName "claude-code" pkgsList) "${name}-claude-code-missing"
          ++ lib.optional (t3OutPkg == null) "${name}-t3-cli-missing"
          ++ lib.optional (!hasPkgName "host-setup-t3-link" pkgsList) "${name}-host-setup-t3-link-missing"
          ++ lib.optional (
            !hasPkgName "host-setup-t3-connect" pkgsList
          ) "${name}-host-setup-t3-connect-missing"
          ++ lib.optional (
            !(lib.hasSuffix "/bin/cloudflared" (
              host.config.home-manager.users.jungblee.home.sessionVariables.T3CODE_CLOUDFLARED_PATH or ""
            ))
          ) "${name}-t3code-cloudflared-session-var-missing"
        ) allHosts
      );
      workstationT3Units = lib.mapAttrs (
        _: host:
        toString host.config.home-manager.users.jungblee.xdg.configFile."systemd/user/t3code.service".source
      ) workstationHosts;
      workstationT3Failures = lib.concatLists (
        lib.mapAttrsToList (
          name: host:
          let
            cfg = host.config;
            hm = cfg.home-manager.users.jungblee;
            t3Service = hm.systemd.user.services.t3code or null;
            svc = if t3Service == null then { } else t3Service.Service or { };
          in
          lib.optional (!(cfg.users.users.jungblee.linger or false)) "${name}-linger-disabled"
          ++ lib.optional (t3Service == null) "${name}-workstation-t3code-unit-missing"
          ++ lib.optional (
            (svc.PrivateUsers or false)
            || (svc.PrivateTmp or false)
            || (svc.ProtectControlGroups or false)
            || (svc.ProtectKernelLogs or false)
            || (svc.ProtectKernelModules or false)
            || (svc.ProtectKernelTunables or false)
          ) "${name}-workstation-t3code-user-namespace-hazard"
          ++ lib.optional (
            !(builtins.any (
              e: lib.hasPrefix "T3CODE_CLOUDFLARED_PATH=" e && lib.hasSuffix "/bin/cloudflared" e
            ) (svc.Environment or [ ]))
          ) "${name}-workstation-t3code-cloudflared-env-missing"
        ) workstationHosts
      );
      allFailures = fleetT3Failures ++ workstationT3Failures;
    in
    if allFailures != [ ] then
      throw "Workstation T3 contract failed: ${lib.concatStringsSep ", " allFailures}"
    else
      pkgs.runCommand "t3-workstation-contract" { } ''
        ${lib.getExe pkgs.python3} - ${lib.escapeShellArg (builtins.toJSON workstationT3Units)} <<'PY'
        import argparse
        import json
        import shlex
        import sys
        from pathlib import Path

        parser = argparse.ArgumentParser(add_help=False, allow_abbrev=False)
        for option in ("--host", "--port", "--base-dir"):
            parser.add_argument(option, action="append")

        for host, unit in json.loads(sys.argv[1]).items():
            lines = Path(unit).read_text(encoding="utf-8").splitlines()
            starts = [line.removeprefix("ExecStart=") for line in lines if line.startswith("ExecStart=")]
            assert len(starts) == 1, (host, starts)
            argv = shlex.split(starts[0])
            assert argv[1:2] == ["serve"], (host, argv)
            args, _ = parser.parse_known_args(argv[2:])
            assert args.host == ["127.0.0.1"], (host, args)
            assert args.port == ["3773"], (host, args)
            assert args.base_dir == ["/home/jungblee/.t3"], (host, args)
        PY

        # Exercise workstation prepare script on temporary state.
        ws_unit=${lib.escapeShellArg workstationT3Units.torvalds}
        ws_prepare="$(${pkgs.gnused}/bin/sed -n 's/^ExecStartPre=//p' "$ws_unit" \
          | ${pkgs.gnugrep}/bin/grep -F -- '/bin/t3-workstation-prepare-runtime')"
        test -x "$ws_prepare"
        mkdir -p ws-prepare/userdata
        substitute "$ws_prepare" "$PWD/ws-prepare/harness" \
          --replace-fail ${lib.escapeShellArg "/home/jungblee/.t3/userdata"} "$PWD/ws-prepare/userdata"
        chmod 700 "$PWD/ws-prepare/harness"
        printf '{"keepSetting":42,"providers":{"codex":{"enabled":false}},"providerInstances":{"custom":{"driver":"custom"},"codex":{"driver":"codex","enabled":false,"config":{"enabled":false,"customFlag":true}},"antigravity":{"driver":"wrong","staleField":true,"config":{"enabled":false}}}}\n' \
          > "$PWD/ws-prepare/userdata/settings.json"
        "$PWD/ws-prepare/harness"
        test "$(stat -c '%a' "$PWD/ws-prepare/userdata/settings.json")" = "600"
        ${lib.getExe pkgs.jq} -e '
          .keepSetting == 42
          and (has("providers") | not)
          and .enableProviderUpdateChecks == false
          and .providerInstances.custom.driver == "custom"
          and .providerInstances.codex.enabled == true
          and .providerInstances.codex.config.customFlag == true
          and (.providerInstances.codex.config | has("enabled") | not)
          and (.providerInstances.codex.config.binaryPath | startswith("/nix/store/"))
          and .providerInstances.antigravity.driver == "antigravity"
          and .providerInstances.antigravity.enabled == true
          and (.providerInstances.antigravity | has("staleField") | not)
          and (.providerInstances.antigravity.config | has("enabled") | not)
          and (.providerInstances.antigravity.config.binaryPath | startswith("/nix/store/"))
          and .providerInstances.claudeAgent.enabled == true
          and (.providerInstances.claudeAgent.config.binaryPath | startswith("/nix/store/"))
        ' "$PWD/ws-prepare/userdata/settings.json" >/dev/null
        test "$(stat -c '%a' "$PWD/ws-prepare/userdata/desktop-settings.json")" = "600"
        ${lib.getExe pkgs.jq} -e '
          .localEnvironmentEnabled == false
          and .serverExposureMode == "local-only"
          and .tailscaleServeEnabled == false
        ' "$PWD/ws-prepare/userdata/desktop-settings.json" >/dev/null

        printf '{"mainWindowMaximized":true,"localEnvironmentEnabled":true,"tailscaleServeEnabled":true}\n' \
          > "$PWD/ws-prepare/userdata/desktop-settings.json"
        "$PWD/ws-prepare/harness"
        test "$(stat -c '%a' "$PWD/ws-prepare/userdata/desktop-settings.json")" = "600"
        ${lib.getExe pkgs.jq} -e '
          .mainWindowMaximized == true
          and .localEnvironmentEnabled == false
          and .serverExposureMode == "local-only"
          and .tailscaleServeEnabled == false
        ' "$PWD/ws-prepare/userdata/desktop-settings.json" >/dev/null

        for file in desktop-settings.json settings.json; do
          target="$PWD/ws-prepare/userdata/$file"
          cp "$target" ws-prepare/original
          for content in "" '{}{"other":42}'; do
            printf '%s' "$content" > "$target"
            if "$PWD/ws-prepare/harness"; then
              echo "accepted empty or concatenated JSON in $file" >&2
              exit 1
            fi
            test "$(cat "$target")" = "$content"
          done
          cp ws-prepare/original "$target"
        done

        touch "$out"
      '';

  t3-link-contract = pkgs.runCommand "t3-link-contract" { } ''
    TORVALDS_T3_LINK_EXE=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-link" torvalds)} \
    ORION_T3_LINK_EXE=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-link" orion)} \
    RUNTIME_SHELL=${lib.escapeShellArg pkgs.runtimeShell} \
    PYTHON3_EXE=${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} \
    JQ_EXE=${lib.escapeShellArg (lib.getExe pkgs.jq)} \
    GREP_EXE=${lib.escapeShellArg (lib.getExe pkgs.gnugrep)} \
      ${lib.getExe pkgs.bash} ${./t3-setup-test.sh} t3-link
    touch "$out"
  '';

  t3-connect-setup-contract = pkgs.runCommand "t3-connect-setup-contract" { } ''
    TORVALDS_T3_CONNECT_EXE=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-connect" torvalds)} \
    ORION_T3_CONNECT_EXE=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-connect" orion)} \
    JQ_EXE=${lib.escapeShellArg (lib.getExe pkgs.jq)} \
    RUNTIME_SHELL=${lib.escapeShellArg pkgs.runtimeShell} \
    PYTHON3_EXE=${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} \
    GREP_EXE=${lib.escapeShellArg (lib.getExe pkgs.gnugrep)} \
      ${lib.getExe pkgs.bash} ${./t3-setup-test.sh} t3-connect
    touch "$out"
  '';

}
