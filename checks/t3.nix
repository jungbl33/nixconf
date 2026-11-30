{
  lib,
  orion,
  pkgs,
}:
let
  orionHome = orion.config.home-manager.users.jungblee;
  t3CodeUnit = orionHome.xdg.configFile."systemd/user/t3code.service".source;
  orionT3CodePackage = lib.findFirst (
    package: lib.getName package == "t3code"
  ) null orionHome.home.packages;
  t3CodeExecutable =
    if orionT3CodePackage == null then
      throw "Orion does not install the pinned T3 Code package."
    else
      lib.getExe orionT3CodePackage;
  t3PairPackage = lib.findFirst (
    package: lib.getName package == "t3-orion-pair"
  ) null orionHome.home.packages;
  t3PairExecutable =
    if t3PairPackage == null then
      throw "Orion does not install the T3 pairing helper."
    else
      lib.getExe t3PairPackage;
  t3CodexConfig = orionHome.home.file.".local/state/codex/t3-orion/config.toml".source;
  t3CodexAuthProjection = orionHome.home.file.".local/state/codex/t3-orion/auth.json".source;

in
{
  t3code-unit-contract = pkgs.runCommand "t3code-unit-contract" { } ''
    ${
      if orion.config.users.users.jungblee.linger then
        ""
      else
        throw "The Orion T3 lifecycle requires Jungblee's lingering user manager."
    }
    ${
      if map lib.getName orionT3CodePackage.providerPackages == [ "codex" ] then
        ""
      else
        throw "The Orion T3 package wrapper must expose only the pinned Codex provider."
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
    assert float(service["TimeoutStopSec"].removesuffix("s")) == 45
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
    for expected in \
      ${lib.escapeShellArg "export CODEX_HOME=/home/jungblee/.local/state/codex/t3-orion"} \
      ${lib.escapeShellArg "export T3CODE_HOME=/home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "export T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false"} \
      ${lib.escapeShellArg "export SSH_AUTH_SOCK=/home/jungblee/.ssh/auth_sock"} \
      ${lib.escapeShellArg "export NIX_LD="} \
      ${lib.escapeShellArg "export NIX_LD_LIBRARY_PATH="} \
      ${lib.escapeShellArg "export FONTCONFIG_FILE="} \
      ${lib.escapeShellArg "export T3CODE_SERVER_BROWSER_SANDBOX=1"} \
      ${lib.escapeShellArg "export T3CODE_PORT=39773"} \
      ${lib.escapeShellArg "export XDG_CONFIG_HOME=/home/jungblee/.config"} \
      ${lib.escapeShellArg (lib.makeBinPath [ orion.pkgs.tailscale ])} \
      ${lib.escapeShellArg (lib.getExe' orion.config.system.build.t3OrionSessionDesktop "t3code-desktop")} \
      ${lib.escapeShellArg "--password-store=gnome-libsecret"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$runner"; then
        echo "generated T3 runner is missing: $expected" >&2
        exit 1
      fi
    done

    if ${pkgs.gnugrep}/bin/grep -Eq -- '--no-sandbox|--password-store=basic' "$runner"; then
      echo "The native T3 owner must preserve sandboxing and encrypted storage" >&2
      exit 1
    fi

    # Worktree setup sends POSIX syntax to an interactive PTY. A user's
    # .bashrc may exec Nushell; the T3-only shell must bypass that startup
    # while preserving command failures for the setup completion sentinel.
    shell="$(${pkgs.gnused}/bin/sed -n 's/^export SHELL=//p' "$runner")"
    test -x "$shell"
    mkdir shell-home
    printf 'exit 93\n' > shell-home/.bashrc
    HOME="$PWD/shell-home" "$shell" -ic 'exit 0' 2>/dev/null
    shell_status=0
    "$shell" -c 'exit 7' || shell_status=$?
    test "$shell_status" -eq 7

    pair=${lib.escapeShellArg t3PairExecutable}
    if ! test -x "$pair"; then
      echo "the Orion T3 pairing helper is not executable" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg t3CodeExecutable} \
      ${lib.escapeShellArg "auth pairing create"} \
      ${lib.escapeShellArg "--base-dir /home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "--ttl 15m"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$pair"; then
        echo "the Orion T3 pairing helper is missing: $expected" >&2
        exit 1
      fi
    done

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
    ${lib.getExe orion.pkgs.python3} - "$prepare" \
      ${lib.escapeShellArg "/home/jungblee/.local/state/t3code/orion/userdata"} \
      "$PWD/prepare-test/state/userdata" \
      ${lib.escapeShellArg t3CodeExecutable} \
      "$PWD/prepare-test/bin/t3-stub" \
      "$PWD/prepare-test/prepare-harness" <<'PY'
    import os
    import sys
    from pathlib import Path

    src, old_dir, new_dir, old_t3, new_t3, out = sys.argv[1:]
    text = Path(src).read_text(encoding="utf-8")
    assert old_dir in text and old_t3 in text, "prepare script paths drifted"
    Path(out).write_text(
        text.replace(old_dir, new_dir).replace(old_t3, new_t3),
        encoding="utf-8",
    )
    os.chmod(out, 0o700)
    PY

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
      and .providerInstances.claudeAgent.driver == "claudeAgent"
      and .providerInstances.claudeAgent.enabled == false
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
    assert set(mcp["enabled_tools"]) == {
        "secondbrain_context",
        "secondbrain_activity_get",
        "secondbrain_activity_synthesis_apply",
        "secondbrain_conversation_open",
        "secondbrain_conversation_get",
        "secondbrain_conversation_list",
        "secondbrain_conversation_reconcile",
        "secondbrain_mutation_apply",
        "secondbrain_schedule_infer_apply",
        "secondbrain_mutation_propose",
        "secondbrain_review_list",
        "secondbrain_review_resolve",
        "secondbrain_structural_audit",
        "secondbrain_semantic_audit_prepare",
    }, "foreground SecondBrain tool allowlist drifted"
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

    for candidate in "$unit" "$runner" "$prepare" "$pair" codex-settings.json; do
      for forbidden in \
        ${lib.escapeShellArg "/root"} \
        ${lib.escapeShellArg "--host 0.0.0.0"} \
        ${lib.escapeShellArg "--tailscale"}; do
        if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$candidate"; then
          echo "generated T3 runtime contains forbidden text: $forbidden" >&2
          exit 1
        fi
      done
    done

    touch "$out"
  '';

  t3-connect-build-contract =
    let
      buildEnv = orionT3CodePackage.unwrapped.env or { };
      required = [
        "T3CODE_CLERK_PUBLISHABLE_KEY"
        "T3CODE_CLERK_JWT_TEMPLATE"
        "T3CODE_CLERK_CLI_OAUTH_CLIENT_ID"
        "T3CODE_RELAY_URL"
      ];
    in
    assert lib.assertMsg (builtins.all (
      key: (buildEnv.${key} or "") != ""
    ) required) "T3's compiled client and CLI need all four public Connect settings.";
    pkgs.runCommand "t3-connect-build-contract" { } ''touch "$out"'';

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

        def run(expect_ok: bool) -> None:
            result = subprocess.run([str(harness)], capture_output=True, text=True)
            assert (result.returncode == 0) == expect_ok, (
                f"expected ok={expect_ok}, got rc={result.returncode}: {result.stderr}"
            )

        run(False)
        assert not state.exists(), "occupied port must refuse before writing state"
        listener.close()

        settings = state / "userdata/desktop-settings.json"
        settings.parent.mkdir(parents=True, mode=0o700)
        settings.write_text('{"presentation":"keep","localEnvironmentEnabled":false}', encoding="utf-8")
        run(True)
        value = json.loads(settings.read_text(encoding="utf-8"))
        assert value["presentation"] == "keep" and value["localEnvironmentEnabled"] is True
        assert value["linuxPasswordStore"] == "gnome-libsecret"
        assert value["serverExposureMode"] == "local-only"
        assert value["tailscaleServeEnabled"] is False
        assert settings.stat().st_mode & 0o777 == 0o600

        settings.write_text("fixture invalid JSON", encoding="utf-8")
        run(False)
        assert settings.read_text(encoding="utf-8") == "fixture invalid JSON"

        settings.unlink()
        target = root / "unrelated.json"
        target.write_text('{"unrelated":true}', encoding="utf-8")
        settings.symlink_to(target)
        run(False)
        assert settings.is_symlink() and target.read_text(encoding="utf-8") == '{"unrelated":true}'
    PY
    touch "$out"
  '';

  t3-activity-tests = pkgs.runCommand "t3-activity-tests" { } ''
    export PYTHONDONTWRITEBYTECODE=1
    export T3_ACTIVITY_BRIDGE=${../hosts/orion/activity-capture/t3-activity-bridge.py}
    export T3_SQLITE_EVENT_EXPORTER=${../hosts/orion/activity-capture/t3-sqlite-event-export.py}
    ${lib.getExe pkgs.python3} -B ${./t3-activity-bridge-test.py}
    ${lib.getExe pkgs.python3} -B ${./t3-sqlite-event-export-test.py}
    touch "$out"
  '';

}
