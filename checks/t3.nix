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

  patchT3WrapperFn = ''
    patch_t3_wrapper() {
      local src="$1"
      local stubs="$2"
      local out="$3"
      ${lib.getExe orion.pkgs.python3} - "$src" "$stubs" "$out" <<'PY'
    import os
    import re
    import sys
    from pathlib import Path

    src, stubs, out = sys.argv[1:]
    text = Path(src).read_text(encoding="utf-8")
    text, bin_count = re.subn(r"^T3_BIN=.*$", f"T3_BIN={stubs}/t3", text, flags=re.M)
    assert bin_count == 1, f"expected 1 T3_BIN assignment in {src}, replaced {bin_count}"
    assert 'export PATH="' in text, f"missing export PATH prefix in {src}"
    text = text.replace('export PATH="', f'export PATH="{stubs}:', 1)
    Path(out).write_text(text, encoding="utf-8")
    os.chmod(out, 0o700)
    PY
    }
  '';
in
{
  t3code-unit-contract =
    let
      t3CodeUnit = orionHome.xdg.configFile."systemd/user/t3code.service".source;
      t3CodeExecutable = lib.getExe orionT3CodePackage;
      t3PairExecutable = findHostT3Exe "t3-orion-pair" orion;
    in
    pkgs.runCommand "t3code-unit-contract" { } ''
      ${
        if
          map lib.getName orionT3CodePackage.providerPackages == [
            "codex"
            "antigravity-cli"
            "claude-code"
          ]
        then
          ""
        else
          throw "The Orion T3 package wrapper must include Codex, Antigravity CLI, and Claude Code."
      }

      unit=${lib.escapeShellArg (toString t3CodeUnit)}
      runner="$(
        ${lib.getExe orion.pkgs.python3} - "$unit" <<'PY'
      import configparser
      import sys
      from pathlib import Path

      unit = configparser.ConfigParser(interpolation=None, strict=False)
      unit.optionxform = str
      unit.read_string(Path(sys.argv[1]).read_text(encoding="utf-8"))
      service = unit["Service"]
      lifecycle = unit["Unit"]
      graphical = "graphical-session.target"
      assert unit["Install"]["WantedBy"].split() == [graphical]
      assert graphical in lifecycle["PartOf"].split()
      assert lifecycle["ConditionEnvironment"] == "DISPLAY"
      assert lifecycle["ConditionFileIsExecutable"] == "/home/jungblee/Projects/SecondBrain/secondbrain"
      assert lifecycle["ConditionPathExists"] == "/home/jungblee/.codex/auth.json"
      assert service["WorkingDirectory"] == "/home/jungblee/.local/share/t3code/workspaces/conversation"
      assert service["Restart"] == "always"
      assert service["RestartPreventExitStatus"].split() == ["78"]
      assert int(lifecycle["StartLimitBurst"]) > 0
      assert 0 < float(lifecycle["StartLimitIntervalSec"].removesuffix("s")) < float("inf")
      assert 0 < float(service["RestartSec"].removesuffix("s")) < float("inf")
      assert service["KillMode"] == "mixed"
      assert 0 < float(service["TimeoutStopSec"].removesuffix("s")) < float("inf")
      assert int(service["UMask"], 8) == 0o077
      assert service.getboolean("NoNewPrivileges")
      assert service.getboolean("RestrictSUIDSGID")

      # These flags imply user namespaces for per-user units. OpenSSH must
      # still observe the root-owned NixOS configuration as UID 0.
      for option in (
          "PrivateTmp", "PrivateUsers", "ProtectControlGroups", "ProtectKernelLogs",
          "ProtectKernelModules", "ProtectKernelTunables",
      ):
          assert service.get(option, "").lower() in {"", "false", "no", "off", "0"}, \
              f"{option} creates an incompatible user namespace"
      print(service["ExecStart"])
      PY
      )"
      if ! test -x "$runner"; then
        echo "generated T3 unit does not reference one executable runner" >&2
        exit 1
      fi

      # Execute patched copies of t3-orion and t3-orion-pair against stubs instead of
      # grepping internal export lines or flag formatting.
      t3_wait_bin="$(${lib.getExe' pkgs.coreutils "realpath"} ${lib.escapeShellArg "${orion.config.system.build.t3OrionSession}/wait-for-keyring/bin/t3-orion-wait-for-keyring"})"
      runner_shell="$(
        ${lib.getExe orion.pkgs.python3} - \
          "$runner" \
          "$t3_wait_bin" \
          ${lib.escapeShellArg (lib.getExe' orion.config.system.build.t3OrionSessionDesktop "t3code-desktop")} \
          ${lib.escapeShellArg pkgs.runtimeShell} \
          ${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} <<'PY'
      import json
      import os
      import shutil
      import subprocess
      import sys
      import tempfile
      from pathlib import Path

      runner_src, old_wait, old_desktop, runtime_shell, python_exe = sys.argv[1:]
      runner_text = Path(runner_src).read_text(encoding="utf-8")
      assert old_wait in runner_text and old_desktop in runner_text, "runner binary paths drifted"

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

      for candidate in "$unit" "$runner" "$pair"; do
        if ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg "/root"} "$candidate"; then
          echo "generated T3 runtime contains forbidden text: /root" >&2
          exit 1
        fi
      done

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
      import json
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
      Path("codex-settings.json").write_text(json.dumps(config, default=str), encoding="utf-8")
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

      for candidate in "$prepare" codex-settings.json; do
        if ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg "/root"} "$candidate"; then
          echo "generated T3 policy contains forbidden text: /root" >&2
          exit 1
        fi
      done

      touch "$out"
    '';

  # This artifact check requires the corrected T3 build; evaluating it never builds it.
  t3-connect-client-contract = pkgs.runCommand "t3-connect-client-contract" { } ''
    ${lib.getExe pkgs.nodejs_24} ${./t3-client-config-test.mjs} \
      ${orionT3CodePackage.unwrapped}/libexec/t3code/apps/server/dist/client/assets
    touch "$out"
  '';

  t3-session-prepare-contract = pkgs.runCommand "t3-session-prepare-contract" { } ''
    prepare=${lib.escapeShellArg "${orion.config.system.build.t3OrionSession}/prepare/bin/t3-orion-desktop-prepare"}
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

        settings.write_text("fixture invalid JSON", encoding="utf-8")
        invalid = run()
        assert invalid.returncode != 0, f"expected invalid JSON failure, got 0: {invalid.stderr}"
        assert settings.read_text(encoding="utf-8") == "fixture invalid JSON"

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

      ${lib.getExe orion.pkgs.python3} - \
        ${lib.escapeShellArg (toString t3CodexConfig)} \
        ${lib.escapeShellArg (toString secretaryCodexProfile)} \
        ${lib.escapeShellArg orionCodexBin} <<'PY'
      import json
      import os
      import subprocess
      import sys
      import tempfile
      import tomllib
      from pathlib import Path

      base_cfg, profile_cfg, codex_bin = sys.argv[1:]
      profile = tomllib.loads(Path(profile_cfg).read_text(encoding="utf-8"))
      assert profile["approval_policy"] == "never", profile
      assert profile["model_reasoning_effort"] == "high", profile
      mcp = profile["mcp_servers"]["secondbrain"]
      assert mcp["required"] is True, mcp
      assert mcp["command"] == "/home/jungblee/Projects/SecondBrain/secondbrain", mcp
      assert mcp["args"] == [
          "mcp",
          "--vault-root", "/home/jungblee/Projects/SecondBrain",
          "--state-root", "/home/jungblee/.local/state/secondbrain/orion-v1",
          "--profile", "synthesizer",
      ], mcp
      assert mcp["enabled_tools"] == [
          "secondbrain_context",
          "secondbrain_activity_get",
          "secondbrain_activity_synthesis_apply",
      ], mcp

      with tempfile.TemporaryDirectory(prefix="weekly-secretary-codex-profile-") as tmp:
          root = Path(tmp)
          fake_home = root / "home"
          codex_home = root / "codex"
          work = root / "work"
          fake_home.mkdir(mode=0o700)
          codex_home.mkdir(mode=0o700)
          work.mkdir(mode=0o700)
          (codex_home / "config.toml").symlink_to(base_cfg)
          (codex_home / "weekly-secretary.config.toml").symlink_to(profile_cfg)
          env = {
              "PATH": os.environ.get("PATH", ""),
              "HOME": str(fake_home),
              "CODEX_HOME": str(codex_home),
          }
          layered = json.loads(
              subprocess.check_output(
                  [codex_bin, "-p", "weekly-secretary", "mcp", "get", "secondbrain", "--json"],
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
                  "-p", "weekly-secretary",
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
      PY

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
      torvaldsT3Unit =
        torvalds.config.home-manager.users.jungblee.xdg.configFile."systemd/user/t3code.service".source;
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
            !(builtins.any (lib.hasInfix "serve --host 127.0.0.1 --port 3773 --base-dir /home/jungblee/.t3") (
              lib.toList (svc.ExecStart or [ ])
            ))
          ) "${name}-workstation-t3code-execstart-drifted"
          ++ lib.optional (
            (svc.PrivateUsers or false)
            || (svc.PrivateTmp or false)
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
    pkgs.runCommand "t3-workstation-contract" { } ''
        ${
          if allFailures == [ ] then
            ""
          else
            throw "Workstation T3 contract failed: ${lib.concatStringsSep ", " allFailures}"
        }

        # Exercise workstation prepare script on temporary state.
        ws_unit=${lib.escapeShellArg (toString torvaldsT3Unit)}
        ws_prepare="$(${pkgs.gnused}/bin/sed -n 's/^ExecStartPre=//p' "$ws_unit" \
          | ${pkgs.gnugrep}/bin/grep -F -- '/bin/t3-workstation-prepare-runtime')"
        test -x "$ws_prepare"
        mkdir -p ws-prepare/userdata
        substitute "$ws_prepare" "$PWD/ws-prepare/harness" \
          --replace-fail ${lib.escapeShellArg "/home/jungblee/.t3/userdata"} "$PWD/ws-prepare/userdata"
        chmod 700 "$PWD/ws-prepare/harness"
      printf '{"keepSetting":42,"providers":{"codex":{"enabled":false}},"providerInstances":{"custom":{"driver":"custom"}}}\n' \
        > "$PWD/ws-prepare/userdata/settings.json"
      "$PWD/ws-prepare/harness"
      test "$(stat -c '%a' "$PWD/ws-prepare/userdata/settings.json")" = "600"
      ${lib.getExe pkgs.jq} -e '
        .keepSetting == 42
        and (has("providers") | not)
        and .enableProviderUpdateChecks == false
        and .providerInstances.custom.driver == "custom"
        and .providerInstances.codex.enabled == true
        and (.providerInstances.codex.config.binaryPath | startswith("/nix/store/"))
        and .providerInstances.antigravity.enabled == true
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

      touch "$out"
    '';

  t3-link-contract = pkgs.runCommand "t3-link-contract" { } ''
    ${patchT3WrapperFn}

    prepare_t3_link_harness() {
      local work="$1"
      local exe="$2"
      local port="$3"
      mkdir -p "$work/stubs"
      printf '#!%s\nprintf "active\\n"\n' ${lib.escapeShellArg pkgs.runtimeShell} > "$work/stubs/systemctl"
      printf '#!%s\nprintf "LISTEN 0 128 127.0.0.1:%s 0.0.0.0:*\\n"\n' \
        ${lib.escapeShellArg pkgs.runtimeShell} "$port" > "$work/stubs/ss"
      printf '#!%s\n' ${lib.escapeShellArg pkgs.runtimeShell} > "$work/stubs/ssh"
      cat >> "$work/stubs/ssh" <<'SH'
    if [ -n "''${T3_STUB_SSH_OUT:-}" ]; then
      printf '%s\n' "$T3_STUB_SSH_OUT"
    fi
    exit "''${T3_STUB_SSH_RC:-1}"
    SH
      printf '#!%s\n' ${lib.escapeShellArg pkgs.runtimeShell} > "$work/stubs/t3"
      cat >> "$work/stubs/t3" <<'SH'
    if [ "$#" -ge 4 ] && [ "$3" = "environment" ] && [ "$4" = "list" ]; then
      if [ "''${T3_STUB_ENV_RC:-0}" -ne 0 ]; then
        echo "stub environment list error" >&2
        exit "$T3_STUB_ENV_RC"
      fi
      exec cat "$T3_STUB_ENV_JSON"
    fi
    if [ "$#" -ge 5 ] && [ "$3" = "environment" ] && [ "$4" = "unlink" ]; then
      if [ -n "''${T3_STUB_UNLINK_LOG:-}" ]; then
        printf '%s\n' "$*" >> "$T3_STUB_UNLINK_LOG"
      fi
      exit 0
    fi
    if [ "$#" -ge 5 ] && [ "$3" = "environment" ] && [ "$4" = "link" ]; then
      if [ -n "''${T3_STUB_LINK_LOG:-}" ]; then
        printf '%s\n' "$*" >> "$T3_STUB_LINK_LOG"
      fi
      exit 0
    fi
    if [ "$#" -ge 5 ] && [ "$3" = "auth" ] && [ "$4" = "pairing" ] && [ "$5" = "create" ]; then
      printf '{"credential":"pair_stub_tok"}\n'
      exit 0
    fi
    echo "unexpected t3-link stub call: $*" >&2
    exit 99
    SH
      chmod +x "$work/stubs/systemctl" "$work/stubs/ss" "$work/stubs/ssh" "$work/stubs/t3"
      patch_t3_wrapper "$exe" "$work/stubs" "$work/t3-link"
    }

    # Behavioral check of host-setup-t3-link (full on Torvalds).
    (
      exe=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-link" torvalds)}
      work="$PWD/t3-link-torvalds"
      "$exe" --help >/dev/null
      for bad_args in "--bogus" "--strict" "--access invalid" "--ttl 5m" "--label foo" "--ttl 5m --status" "--force --status" "--access full-access --code" "bogushost"; do
        if "$exe" $bad_args >/dev/null 2>&1; then
          echo "torvalds: host-setup-t3-link accepted $bad_args" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
      done
      for empty_flag in --ttl --label --access --from --unlink; do
        if "$exe" "$empty_flag" "" >/dev/null 2>&1; then
          echo "torvalds: host-setup-t3-link accepted empty $empty_flag" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
      done

      prepare_t3_link_harness "$work" "$exe" 3773

      printf '%s\n' '[{"label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' > "$work/all-reachable.json"
      T3_STUB_ENV_JSON="$work/all-reachable.json" "$work/t3-link" --status --strict >/dev/null

      ${lib.getExe pkgs.jq} '.[0].status = "unreachable"' "$work/all-reachable.json" > "$work/one-offline.json"
      T3_STUB_ENV_JSON="$work/one-offline.json" "$work/t3-link" --status >/dev/null
      if T3_STUB_ENV_JSON="$work/one-offline.json" "$work/t3-link" --status --strict >/dev/null 2>&1; then
        echo "torvalds: --status --strict succeeded with unreachable peer" >&2
        exit 1
      fi

      printf '[]\n' > "$work/empty.json"
      if T3_STUB_ENV_JSON="$work/empty.json" "$work/t3-link" --status >/dev/null 2>&1; then
        echo "torvalds: --status succeeded with missing peers" >&2
        exit 1
      fi

      # t3 environment list errors must fail without claiming [NOT LINKED].
      if T3_STUB_ENV_RC=1 "$work/t3-link" --status > "$work/list-err-status.log" 2>&1; then
        echo "torvalds: --status succeeded when t3 environment list failed" >&2
        exit 1
      fi
      if ${pkgs.gnugrep}/bin/grep -Fq "NOT LINKED" "$work/list-err-status.log"; then
        echo "torvalds: --status falsely claimed NOT LINKED on environment list failure" >&2
        exit 1
      fi
      if T3_STUB_ENV_RC=1 "$work/t3-link" --unlink orion >/dev/null 2>&1; then
        echo "torvalds: --unlink succeeded when t3 environment list failed" >&2
        exit 1
      fi

      # --force must preserve an existing link if acquiring a replacement pairing code fails.
      printf '%s\n' '[{"environmentId":"env_orion","label":"orion","urls":["https://t3.orion.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' > "$work/linked-with-id.json"
      if T3_STUB_ENV_JSON="$work/linked-with-id.json" T3_STUB_SSH_RC=1 T3_STUB_UNLINK_LOG="$work/unlink-fail.log" "$work/t3-link" --force orion >/dev/null 2>&1; then
        echo "torvalds: --force orion succeeded despite SSH failure in non-interactive mode" >&2
        exit 1
      fi
      test ! -s "$work/unlink-fail.log"

      # Mismatched URL or extra tokens from SSH auto-mint must be rejected without unlinking.
      for bad_ssh_out in \
        "https://t3.neumann.tailscale.jungbl33.com wrong_host_code" \
        "https://t3.orion.tailscale.jungbl33.com extra_code trailing_tok"; do
        if T3_STUB_ENV_JSON="$work/linked-with-id.json" \
          T3_STUB_SSH_RC=0 \
          T3_STUB_SSH_OUT="$bad_ssh_out" \
          T3_STUB_UNLINK_LOG="$work/unlink-bad-ssh.log" \
          "$work/t3-link" --force orion >/dev/null 2>&1; then
          echo "torvalds: --force orion accepted malformed SSH pairing output: $bad_ssh_out" >&2
          exit 1
        fi
      done
      test ! -s "$work/unlink-bad-ssh.log"

      # --force unlinks existing environmentId only after acquiring a replacement pairing code.
      T3_STUB_ENV_JSON="$work/linked-with-id.json" \
        T3_STUB_SSH_RC=0 \
        T3_STUB_SSH_OUT="https://t3.orion.tailscale.jungbl33.com fresh_code_123" \
        T3_STUB_UNLINK_LOG="$work/unlink-ok.log" \
        T3_STUB_LINK_LOG="$work/link-ok.log" \
        "$work/t3-link" --force orion >/dev/null
      ${pkgs.gnugrep}/bin/grep -Fq -- "env_orion" "$work/unlink-ok.log"
      ${pkgs.gnugrep}/bin/grep -Fq -- "fresh_code_123" "$work/link-ok.log"

      code_line="$("$work/t3-link" --code --label testpeer)"
      test "$code_line" = "https://t3.torvalds.tailscale.jungbl33.com pair_stub_tok"
    )

    # Host wiring check of host-setup-t3-link on Orion (port 39773 and peers).
    (
      exe=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-link" orion)}
      work="$PWD/t3-link-orion"
      prepare_t3_link_harness "$work" "$exe" 39773

      printf '%s\n' '[{"label":"neumann","urls":["https://t3.neumann.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"torvalds","urls":["https://t3.torvalds.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"},{"label":"turing","urls":["https://t3.turing.tailscale.jungbl33.com"],"access":"full-access","expiresAt":"2027-01-01T00:00:00Z","status":"reachable"}]' > "$work/all-reachable.json"
      T3_STUB_ENV_JSON="$work/all-reachable.json" "$work/t3-link" --status --strict >/dev/null

      code_line="$("$work/t3-link" --code --label testpeer)"
      test "$code_line" = "https://t3.orion.tailscale.jungbl33.com pair_stub_tok"
    )

    touch "$out"
  '';

  t3-connect-setup-contract = pkgs.runCommand "t3-connect-setup-contract" { } ''
    ${patchT3WrapperFn}

    prepare_t3_connect_harness() {
      local work="$1"
      local exe="$2"
      mkdir -p "$work/stubs"
      cat > "$work/stubs/systemctl" <<EOF
    #!${pkgs.runtimeShell}
    case "\$2" in
      is-active) exit 0 ;;
      restart) printf '%s\n' "\$*" >> "$work/restarts.log" ;;
    esac
    EOF
      printf '#!%s\n' ${lib.escapeShellArg pkgs.runtimeShell} > "$work/stubs/t3"
      cat >> "$work/stubs/t3" <<'SH'
    if [ "$#" -ge 2 ] && [ "$1" = "connect" ] && [ "$2" = "status" ]; then
      exec cat "$T3_STUB_CONNECT_JSON"
    fi
    if [ "$#" -ge 2 ] && [ "$1" = "connect" ] && [ "$2" = "link" ]; then
      if [ -n "''${T3_STUB_CONNECT_LINK_LOG:-}" ]; then
        printf '%s\n' "$*" >> "$T3_STUB_CONNECT_LINK_LOG"
      fi
      if [ -n "''${T3_STUB_CONNECT_AFTER_JSON:-}" ] && [ -n "''${T3_STUB_CONNECT_JSON:-}" ]; then
        cp "$T3_STUB_CONNECT_AFTER_JSON" "$T3_STUB_CONNECT_JSON"
      fi
      exit 0
    fi
    echo "unexpected t3-connect stub call: $*" >&2
    exit 99
    SH
      chmod +x "$work/stubs/systemctl" "$work/stubs/t3"
      patch_t3_wrapper "$exe" "$work/stubs" "$work/t3-connect"
    }

    # Behavioral check of host-setup-t3-connect (full on Torvalds).
    (
      exe=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-connect" torvalds)}
      work="$PWD/t3-connect-torvalds"
      "$exe" --help >/dev/null
      for bad_args in "--bogus" "--status --force" "--status --headless"; do
        if "$exe" $bad_args >/dev/null 2>&1; then
          echo "torvalds: host-setup-t3-connect accepted $bad_args" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
      done

      prepare_t3_connect_harness "$work" "$exe"

      printf '{"desired":true,"authenticated":true,"linked":true,"revoked":false,"relayUrl":"https://relay.t3.codes","relayClient":{"status":"available"},"linkMode":"managed","reachability":{"status":"reachable"}}\n' > "$work/reachable.json"
      printf '{"desired":false,"authenticated":false,"linked":false,"revoked":false,"relayUrl":null,"relayClient":{"status":"available"},"linkMode":"managed","reachability":null}\n' > "$work/unlinked.json"
      printf '{"desired":true,"authenticated":true,"linked":true,"revoked":true,"relayUrl":"https://relay.t3.codes","relayClient":{"status":"available"},"linkMode":"managed","reachability":null}\n' > "$work/revoked.json"
      T3_STUB_CONNECT_JSON="$work/reachable.json" "$work/t3-connect" --status >/dev/null
      for failing in unlinked revoked; do
        if T3_STUB_CONNECT_JSON="$work/$failing.json" "$work/t3-connect" --status >/dev/null 2>&1; then
          echo "torvalds: --status succeeded for $failing state" >&2
          exit 1
        fi
      done

      cp "$work/unlinked.json" "$work/state.json"
      T3_STUB_CONNECT_JSON="$work/state.json" \
        T3_STUB_CONNECT_AFTER_JSON="$work/reachable.json" \
        T3_STUB_CONNECT_LINK_LOG="$work/links.log" \
        "$work/t3-connect" >/dev/null
      ${pkgs.gnugrep}/bin/grep -q '^connect link --base-dir /home/jungblee/\.t3$' "$work/links.log"
      ${pkgs.gnugrep}/bin/grep -q '^--user restart t3code\.service$' "$work/restarts.log"
    )

    # Host wiring check of host-setup-t3-connect on Orion (/home/jungblee/.local/state/t3code/orion).
    (
      exe=${lib.escapeShellArg (findHostT3Exe "host-setup-t3-connect" orion)}
      work="$PWD/t3-connect-orion"
      prepare_t3_connect_harness "$work" "$exe"

      printf '{"desired":true,"authenticated":true,"linked":true,"revoked":false,"relayUrl":"https://relay.t3.codes","relayClient":{"status":"available"},"linkMode":"managed","reachability":{"status":"reachable"}}\n' > "$work/reachable.json"
      printf '{"desired":false,"authenticated":false,"linked":false,"revoked":false,"relayUrl":null,"relayClient":{"status":"available"},"linkMode":"managed","reachability":null}\n' > "$work/unlinked.json"
      cp "$work/unlinked.json" "$work/state.json"
      T3_STUB_CONNECT_JSON="$work/state.json" \
        T3_STUB_CONNECT_AFTER_JSON="$work/reachable.json" \
        T3_STUB_CONNECT_LINK_LOG="$work/links.log" \
        "$work/t3-connect" >/dev/null
      ${pkgs.gnugrep}/bin/grep -q '^connect link --base-dir /home/jungblee/\.local/state/t3code/orion$' "$work/links.log"
      ${pkgs.gnugrep}/bin/grep -q '^--user restart t3code\.service$' "$work/restarts.log"
    )

    touch "$out"
  '';

}
