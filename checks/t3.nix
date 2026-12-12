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
        p: (lib.getName p) == pkgName && (p.outputName or "out") == "out"
      ) null host.config.home-manager.users.jungblee.home.packages;
    in
    if pkg == null then
      throw "${host.config.networking.hostName} is missing ${pkgName}."
    else
      lib.getExe pkg;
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
        assert one("Unit", "ConditionPathExists") == "/home/jungblee/.codex/auth.json"
        assert one("Service", "WorkingDirectory") == "/home/jungblee"
        assert one("Service", "Restart") == "always"
        assert one("Service", "RestartPreventExitStatus").split() == ["78"]
        burst = int(one("Unit", "StartLimitBurst"))
        interval = float(one("Unit", "StartLimitIntervalSec").removesuffix("s"))
        restart_sec = float(one("Service", "RestartSec").removesuffix("s"))
        assert burst > 0
        assert 0 < interval < float("inf")
        assert 0 < restart_sec < float("inf")
        assert interval > burst * restart_sec, (interval, burst, restart_sec)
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
            ${lib.escapeShellArg (findHostT3Exe "t3-orion-unlock-keyring" orion)} \
            ${lib.escapeShellArg orion.config.age.secrets.t3-login-keyring.path} \
            ${lib.escapeShellArg (lib.getExe' orionT3CodePackage.desktop "t3code-desktop")} \
            ${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} <<'PY'
        import json
        import os
        import shutil
        import subprocess
        import sys
        import tempfile
        from pathlib import Path

        runner_src, old_unlock, expected_secret, old_desktop, python_exe = sys.argv[1:]
        runner_text = Path(runner_src).read_text(encoding="utf-8")
        assert old_unlock in runner_text, f"unlock-keyring path drifted: {old_unlock}"
        assert os.access(old_unlock, os.X_OK), f"unlock-keyring is not executable: {old_unlock}"
        assert old_desktop in runner_text, "runner desktop binary path drifted"

        with tempfile.TemporaryDirectory(prefix="t3-runner-test-") as tmp:
            root = Path(tmp)
            stub_unlock = root / "unlock-keyring"
            stub_desktop = root / "t3code-desktop"
            harness = root / "t3-orion"
            capture_path = root / "capture.json"
            unlock_args_path = root / "unlock-args.json"

            stub_unlock.write_text(
                f"#!{python_exe}\n"
                "import json, os, sys\n"
                "from pathlib import Path\n"
                "Path(os.environ['T3_UNLOCK_ARGS']).write_text(json.dumps(sys.argv[1:]), encoding='utf-8')\n"
                "raise SystemExit(int(os.environ.get('T3_WAIT_RC', '0')))\n",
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
                runner_text.replace(old_unlock, str(stub_unlock)).replace(old_desktop, str(stub_desktop)),
                encoding="utf-8",
            )
            for p in (stub_unlock, stub_desktop, harness):
                os.chmod(p, 0o700)

            env = os.environ.copy()
            env["T3_RUNNER_CAPTURE"] = str(capture_path)
            env["T3_UNLOCK_ARGS"] = str(unlock_args_path)
            for expected_rc in (1, 78):
                unlock_args_path.unlink(missing_ok=True)
                env["T3_WAIT_RC"] = str(expected_rc)
                failed = subprocess.run([str(harness)], env=env)
                assert failed.returncode == expected_rc, (
                    f"expected keyring exit {expected_rc} to propagate, got {failed.returncode}"
                )
                assert json.loads(unlock_args_path.read_text(encoding="utf-8")) == [expected_secret]
                assert not capture_path.exists()

            unlock_args_path.unlink(missing_ok=True)
            env["T3_WAIT_RC"] = "0"
            subprocess.run([str(harness)], check=True, env=env)
            assert json.loads(unlock_args_path.read_text(encoding="utf-8")) == [expected_secret]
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
            nix_ld = Path(cenv["NIX_LD"])
            assert nix_ld.is_absolute() and nix_ld.is_file() and os.access(nix_ld, os.X_OK), cenv["NIX_LD"]
            assert cenv.get("NIX_LD_LIBRARY_PATH")
            fontconfig = Path(cenv["FONTCONFIG_FILE"])
            assert fontconfig.is_absolute() and fontconfig.is_file() and os.access(fontconfig, os.R_OK), cenv["FONTCONFIG_FILE"]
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

      # Exercise the generated policy reconciler against temporary state instead
      # of grepping jq source syntax.
      mkdir -p prepare-test/state/userdata
      substitute "$prepare" "$PWD/prepare-test/prepare-harness" \
        --replace-fail \
          ${lib.escapeShellArg "/home/jungblee/.local/state/t3code/orion/userdata"} \
          "$PWD/prepare-test/state/userdata"
      chmod 700 "$PWD/prepare-test/prepare-harness"

      "$PWD/prepare-test/prepare-harness"
      test "$(stat -c '%a' "$PWD/prepare-test/state/userdata/settings.json")" = "600"
      ${lib.getExe pkgs.jq} -e \
        --arg codex ${lib.escapeShellArg (findHostT3Exe "codex" orion)} \
        --arg agy ${lib.escapeShellArg (findHostT3Exe "antigravity-cli" orion)} \
        --arg claude ${lib.escapeShellArg (findHostT3Exe "claude-code" orion)} '
        .enableProviderUpdateChecks == false
        and (has("providers") | not)
        and .textGenerationModelSelection.instanceId == "codex"
        and ((.textGenerationModelSelection.model | type) == "string" and (.textGenerationModelSelection.model | length) > 0)
        and .providerInstances.codex.driver == "codex"
        and .providerInstances.codex.enabled == true
        and .providerInstances.codex.config.binaryPath == $codex
        and .providerInstances.codex.config.homePath == "/home/jungblee/.local/state/codex/t3-orion"
        and .providerInstances.codex.config.shadowHomePath == ""
        and .providerInstances.codex.config.launchArgs == "--strict-config"
        and .providerInstances.antigravity.driver == "antigravity"
        and .providerInstances.antigravity.enabled == true
        and .providerInstances.antigravity.config.binaryPath == $agy
        and .providerInstances.claudeAgent.driver == "claudeAgent"
        and .providerInstances.claudeAgent.enabled == true
        and .providerInstances.claudeAgent.config.binaryPath == $claude
      ' "$PWD/prepare-test/state/userdata/settings.json" >/dev/null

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
      "$PWD/prepare-test/prepare-harness"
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
      assert config["approval_policy"] == "on-request"
      assert config["approvals_reviewer"] == "auto_review"
      assert config["check_for_update_on_startup"] is False
      assert isinstance(config.get("model"), str) and config["model"]
      assert isinstance(config.get("model_reasoning_effort"), str) and config["model_reasoning_effort"]
      assert config["sandbox_mode"] == "workspace-write"
      assert config["features"]["tool_call_mcp_elicitation"] is False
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
      ${lib.getExe orion.pkgs.python3} - \
        ${lib.escapeShellArg (toString t3CodeUnit)} \
        ${lib.escapeShellArg (findHostT3Exe "codex" orion)} \
        ${lib.escapeShellArg (lib.getExe orion.pkgs.python3)} <<'PY'
      import json
      import os
      import pwd
      import shlex
      import socket
      import subprocess
      import sys
      import tempfile
      from pathlib import Path

      unit_path, codex_exe, python_exe = sys.argv[1:]
      exec_pre = [
          line.split("=", 1)[1].strip()
          for line in Path(unit_path).read_text(encoding="utf-8").splitlines()
          if line.startswith("ExecStartPre=")
      ]
      assert len(exec_pre) == 2, f"expected 2 ordered ExecStartPre commands, got {exec_pre!r}"
      preflight_src, prepare_src = exec_pre
      assert preflight_src.endswith("/bin/t3-orion-preflight") and os.access(preflight_src, os.X_OK), preflight_src
      assert prepare_src.endswith("/bin/t3-orion-prepare-runtime") and os.access(prepare_src, os.X_OK), prepare_src

      preflight_text = Path(preflight_src).read_text(encoding="utf-8")
      prepare_text = Path(prepare_src).read_text(encoding="utf-8")
      old_t3_state = "/home/jungblee/.local/state/t3code/orion"
      old_codex_home = "/home/jungblee/.local/state/codex/t3-orion"
      old_codex_auth = "/home/jungblee/.codex/auth.json"
      old_home_assign = f"HOME={shlex.quote('/home/jungblee')}"
      assert old_t3_state in preflight_text and "sport = :39773" in preflight_text
      assert old_home_assign in preflight_text
      assert codex_exe in preflight_text and f"{old_t3_state}/userdata" in prepare_text

      current_user = pwd.getpwuid(os.getuid()).pw_name

      with tempfile.TemporaryDirectory(prefix="orion-session-prepare-") as directory, socket.socket() as listener:
          root = Path(directory)
          fake_home = root / "home"
          t3_state = fake_home / ".local/state/t3code/orion"
          codex_home = fake_home / ".local/state/codex/t3-orion"
          codex_auth = fake_home / ".codex/auth.json"
          codex_args_path = root / "codex-args.json"
          stub_codex = root / "stub-codex"
          stub_codex.write_text(
              f"#!{python_exe}\n"
              "import json, os, sys\n"
              "from pathlib import Path\n"
              "Path(os.environ['T3_CODEX_CAPTURE']).write_text("
              "json.dumps({'argv': sys.argv[1:], 'home': os.environ.get('HOME'), 'codex_home': os.environ.get('CODEX_HOME')}), encoding='utf-8')\n",
              encoding="utf-8",
          )
          os.chmod(stub_codex, 0o700)

          listener.bind(("127.0.0.1", 0))
          listener.listen()
          port = listener.getsockname()[1]

          preflight = root / "t3-orion-preflight"
          preflight.write_text(
              preflight_text
              .replace("sport = :39773", f"sport = :{port}")
              .replace(old_t3_state, str(t3_state))
              .replace(old_codex_home, str(codex_home))
              .replace(old_codex_auth, str(codex_auth))
              .replace(old_home_assign, f"HOME={shlex.quote(str(fake_home))}")
              .replace("jungblee:700", f"{current_user}:700")
              .replace("jungblee:600", f"{current_user}:600")
              .replace(codex_exe, str(stub_codex)),
              encoding="utf-8",
          )
          prepare = root / "t3-orion-prepare-runtime"
          prepare.write_text(
              prepare_text.replace(f"{old_t3_state}/userdata", str(t3_state / "userdata")),
              encoding="utf-8",
          )
          os.chmod(preflight, 0o700)
          os.chmod(prepare, 0o700)

          env = {**os.environ, "T3_CODEX_CAPTURE": str(codex_args_path)}

          def run_sequence() -> tuple[subprocess.CompletedProcess[str], subprocess.CompletedProcess[str] | None]:
              p1 = subprocess.run([str(preflight)], capture_output=True, text=True, env=env)
              if p1.returncode != 0:
                  return p1, None
              return p1, subprocess.run([str(prepare)], capture_output=True, text=True, env=env)

          # 1. Occupied port fails in preflight even when all private roots are valid, without creating userdata.
          t3_state.mkdir(parents=True, mode=0o700)
          os.chmod(t3_state, 0o700)
          codex_home.mkdir(parents=True, mode=0o700)
          os.chmod(codex_home, 0o700)
          codex_auth.parent.mkdir(parents=True, mode=0o700)
          codex_auth.write_text('{"token":"ok"}\n', encoding="utf-8")
          os.chmod(codex_auth, 0o600)
          p1, _ = run_sequence()
          assert p1.returncode != 0 and "occupied" in p1.stderr, p1
          assert not (t3_state / "userdata").exists()
          listener.close()

          # 2. Symlinked or permissive private roots fail in preflight before any settings write.
          t3_state.rmdir()
          redirect = root / "redirect"
          redirect.mkdir(mode=0o700)
          t3_state.symlink_to(redirect)
          p1, _ = run_sequence()
          assert p1.returncode != 0 and not (redirect / "userdata").exists()
          t3_state.unlink()

          t3_state.mkdir(mode=0o755)
          os.chmod(t3_state, 0o755)
          p1, _ = run_sequence()
          assert p1.returncode != 0 and not (t3_state / "userdata").exists()
          os.chmod(t3_state, 0o700)

          # 3. Permissive, non-object, or multi-document codex auth fails preflight before writing settings.
          os.chmod(codex_auth, 0o644)
          p1, _ = run_sequence()
          assert p1.returncode != 0
          os.chmod(codex_auth, 0o600)
          for bad_auth in ('[]\n', '[]\n{"token":"ok"}\n', '{"a":1}{"b":2}\n'):
              codex_auth.write_text(bad_auth, encoding="utf-8")
              p1, _ = run_sequence()
              assert p1.returncode != 0, (bad_auth, p1)
          codex_auth.write_text('{"token":"ok"}\n', encoding="utf-8")

          # 4. Valid preflight invokes strict codex check, then prepare writes both JSON files.
          settings = t3_state / "userdata/desktop-settings.json"
          settings.parent.mkdir(parents=True, mode=0o700)
          settings.write_text('{"presentation":"keep","localEnvironmentEnabled":false}', encoding="utf-8")
          p1, p2 = run_sequence()
          assert p1.returncode == 0 and p2 is not None and p2.returncode == 0, (p1, p2)
          codex_capture = json.loads(codex_args_path.read_text(encoding="utf-8"))
          assert codex_capture["argv"] == ["--strict-config", "app-server", "--listen", "stdio://"]
          assert codex_capture["home"] == str(fake_home)
          assert codex_capture["codex_home"] == str(codex_home)

          value = json.loads(settings.read_text(encoding="utf-8"))
          assert value["presentation"] == "keep" and value["localEnvironmentEnabled"] is True
          assert value["linuxPasswordStore"] == "gnome-libsecret"
          assert value["serverExposureMode"] == "local-only"
          assert value["tailscaleServeEnabled"] is False
          assert settings.stat().st_mode & 0o777 == 0o600

          for content in ("fixture invalid JSON", "", '{}\n{"second": true}'):
              settings.write_text(content, encoding="utf-8")
              _, invalid = run_sequence()
              assert invalid is not None and invalid.returncode != 0, f"accepted {content!r}: {invalid}"
              assert settings.read_text(encoding="utf-8") == content

          settings.unlink()
          target = root / "unrelated.json"
          target.write_text('{"unrelated":true}', encoding="utf-8")
          settings.symlink_to(target)
          _, symlinked = run_sequence()
          assert symlinked is not None and symlinked.returncode != 0
          assert settings.is_symlink() and target.read_text(encoding="utf-8") == '{"unrelated":true}'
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
      workstationT3Units = lib.mapAttrs (_: host: {
        unit =
          toString
            host.config.home-manager.users.jungblee.xdg.configFile."systemd/user/t3code.service".source;
        exe = findHostT3Exe "t3code" host;
      }) workstationHosts;
      durationSeconds =
        value:
        if builtins.isInt value then
          value
        else if builtins.isString value then
          let
            m = builtins.match "^([0-9]+)(s|sec|m|min)?$" value;
          in
          if m == null then
            null
          else
            let
              n = lib.toIntBase10 (builtins.elemAt m 0);
              u = builtins.elemAt m 1;
            in
            if u == "m" || u == "min" then n * 60 else n
        else
          null;
      workstationT3Failures = lib.concatLists (
        lib.mapAttrsToList (
          name: host:
          let
            cfg = host.config;
            hm = cfg.home-manager.users.jungblee;
            t3Service = hm.systemd.user.services.t3code or null;
            unit = if t3Service == null then { } else t3Service.Unit or { };
            svc = if t3Service == null then { } else t3Service.Service or { };
            startLimitOk =
              let
                interval = durationSeconds (unit.StartLimitIntervalSec or null);
                burst = unit.StartLimitBurst or null;
                restartSec = durationSeconds (svc.RestartSec or null);
              in
              (svc.Restart or null) == "on-failure"
              && interval != null
              && builtins.isInt burst
              && restartSec != null
              && burst > 0
              && restartSec > 0
              && interval > burst * restartSec;
          in
          lib.optional (!(cfg.users.users.jungblee.linger or false)) "${name}-linger-disabled"
          ++ lib.optional (t3Service == null) "${name}-workstation-t3code-unit-missing"
          ++ lib.optional (!startLimitOk) "${name}-workstation-t3code-start-limit-unreachable"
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

        for host, entry in json.loads(sys.argv[1]).items():
            lines = Path(entry["unit"]).read_text(encoding="utf-8").splitlines()
            starts = [line.removeprefix("ExecStart=") for line in lines if line.startswith("ExecStart=")]
            assert len(starts) == 1, (host, starts)
            argv = shlex.split(starts[0])
            assert argv[:2] == [entry["exe"], "serve"], (host, argv, entry["exe"])
            args, _ = parser.parse_known_args(argv[2:])
            assert args.host == ["127.0.0.1"], (host, args)
            assert args.port == ["3773"], (host, args)
            assert args.base_dir == ["/home/jungblee/.t3"], (host, args)
        PY

        # Exercise workstation prepare script on temporary state.
        ws_unit=${lib.escapeShellArg workstationT3Units.torvalds.unit}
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
        ${lib.getExe pkgs.jq} -e \
          --arg codex ${lib.escapeShellArg (findHostT3Exe "codex" torvalds)} \
          --arg agy ${lib.escapeShellArg (findHostT3Exe "antigravity-cli" torvalds)} \
          --arg claude ${lib.escapeShellArg (findHostT3Exe "claude-code" torvalds)} '
          .keepSetting == 42
          and (has("providers") | not)
          and .enableProviderUpdateChecks == false
          and .providerInstances.custom.driver == "custom"
          and .providerInstances.codex.enabled == true
          and .providerInstances.codex.config.customFlag == true
          and (.providerInstances.codex.config | has("enabled") | not)
          and .providerInstances.codex.config.binaryPath == $codex
          and .providerInstances.antigravity.driver == "antigravity"
          and .providerInstances.antigravity.enabled == true
          and (.providerInstances.antigravity | has("staleField") | not)
          and (.providerInstances.antigravity.config | has("enabled") | not)
          and .providerInstances.antigravity.config.binaryPath == $agy
          and .providerInstances.claudeAgent.enabled == true
          and .providerInstances.claudeAgent.config.binaryPath == $claude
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
            printf '%s' "$content" | cmp - "$target"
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
