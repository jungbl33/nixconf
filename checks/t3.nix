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
  t3TailnetLaunchUnit = "${
    orion.config.systemd.units."t3code-tailnet-launch.service".unit
  }/t3code-tailnet-launch.service";
  t3TailscaleServeUnit = "${
    orion.config.systemd.units."t3code-tailscale-serve.service".unit
  }/t3code-tailscale-serve.service";
  t3TailnetOnboardPackage = lib.findFirst (
    package: lib.getName package == "orion-t3-tailnet-onboard"
  ) null orion.config.environment.systemPackages;
  t3TailnetBrokerTestSource = pkgs.writeText "t3-tailnet-launch.py" (
    builtins.readFile ../hosts/orion/t3/t3-tailnet-launch.py
  );
  t3TailnetLaunchTestSource = pkgs.writeText "t3-tailnet-launch-test.py" (
    builtins.readFile ./t3-tailnet-launch-test.py
  );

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
    for expected in \
      ${lib.escapeShellArg "WantedBy=graphical-session.target"} \
      ${lib.escapeShellArg "ConditionEnvironment=DISPLAY"} \
      ${lib.escapeShellArg "PartOf=graphical-session.target"} \
      ${lib.escapeShellArg "ConditionFileIsExecutable=/home/jungblee/Projects/SecondBrain/secondbrain"} \
      ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.codex/auth.json"} \
      ${lib.escapeShellArg "WorkingDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
      ${lib.escapeShellArg "Restart=always"} \
      ${lib.escapeShellArg "RestartSec=5"} \
      ${lib.escapeShellArg "TimeoutStopSec=45"} \
      ${lib.escapeShellArg "KillMode=mixed"} \
      ${lib.escapeShellArg "UMask=0077"} \
      ${lib.escapeShellArg "StartLimitIntervalSec=300"} \
      ${lib.escapeShellArg "StartLimitBurst=5"} \
      ${lib.escapeShellArg "NoNewPrivileges=true"} \
      ${lib.escapeShellArg "RestrictSUIDSGID=true"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$unit"; then
        echo "generated T3 unit is missing: $expected" >&2
        exit 1
      fi
    done

    runner="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$unit")"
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

    if ${pkgs.gnugrep}/bin/grep -Eq -- '--no-sandbox|--mode web|--password-store=basic' "$runner"; then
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

    # These settings implicitly create a user namespace for per-user units.
    # OpenSSH must continue to observe root-owned NixOS configuration as UID 0.
    for forbidden in \
      ${lib.escapeShellArg "PrivateTmp="} \
      ${lib.escapeShellArg "PrivateUsers="} \
      ${lib.escapeShellArg "ProtectControlGroups="} \
      ${lib.escapeShellArg "ProtectKernelLogs="} \
      ${lib.escapeShellArg "ProtectKernelModules="} \
      ${lib.escapeShellArg "ProtectKernelTunables="}; do
      if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$unit"; then
        echo "generated T3 unit creates an incompatible user namespace: $forbidden" >&2
        exit 1
      fi
    done

    pair=${lib.escapeShellArg t3PairExecutable}
    if ! test -x "$pair"; then
      echo "the Orion T3 pairing helper is not executable" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg t3CodeExecutable} \
      ${lib.escapeShellArg "pair"} \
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
    for expected in \
      ${lib.escapeShellArg "enableProviderUpdateChecks: false"} \
      ${lib.escapeShellArg ".providerInstances = {}"} \
      ${lib.escapeShellArg "launchArgs: \"--strict-config\""} \
      ${lib.escapeShellArg "claudeAgent: ((.providers.claudeAgent // {}) * { enabled: false })"} \
      ${lib.escapeShellArg "cursor: ((.providers.cursor // {}) * { enabled: false })"} \
      ${lib.escapeShellArg "grok: ((.providers.grok // {}) * { enabled: false })"} \
      ${lib.escapeShellArg "opencode: ((.providers.opencode // {}) * { enabled: false })"} \
      ${lib.escapeShellArg t3CodeExecutable} \
      ${lib.escapeShellArg "project add"} \
      ${lib.escapeShellArg "--base-dir /home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "--title Conversation"} \
      ${lib.escapeShellArg "/home/jungblee/.local/share/t3code/workspaces/conversation"} \
      ${lib.escapeShellArg "An active project already exists for"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$prepare"; then
        echo "generated T3 policy reconciler is missing: $expected" >&2
        exit 1
      fi
    done

    codex_config=${lib.escapeShellArg (toString t3CodexConfig)}
    for expected in \
      ${lib.escapeShellArg "approval_policy = \"on-request\""} \
      ${lib.escapeShellArg "approvals_reviewer = \"auto_review\""} \
      ${lib.escapeShellArg "check_for_update_on_startup = false"} \
      ${lib.escapeShellArg "model = \"gpt-5.6-sol\""} \
      ${lib.escapeShellArg "model_reasoning_effort = \"max\""} \
      ${lib.escapeShellArg "sandbox_mode = \"workspace-write\""} \
      ${lib.escapeShellArg "tool_call_mcp_elicitation = false"} \
      ${lib.escapeShellArg "command = \"/home/jungblee/Projects/SecondBrain/secondbrain\""} \
      ${lib.escapeShellArg "default_tools_approval_mode = \"approve\""} \
      ${lib.escapeShellArg "required = false"} \
      ${lib.escapeShellArg "startup_timeout_sec = 15"} \
      ${lib.escapeShellArg "tool_timeout_sec = 120"} \
      ${lib.escapeShellArg "[projects.\"/home/jungblee/.local/share/t3code/workspaces/conversation\"]"} \
      ${lib.escapeShellArg "trust_level = \"trusted\""} \
      ${lib.escapeShellArg "secondbrain_context"} \
      ${lib.escapeShellArg "secondbrain_conversation_open"} \
      ${lib.escapeShellArg "secondbrain_conversation_get"} \
      ${lib.escapeShellArg "secondbrain_conversation_list"} \
      ${lib.escapeShellArg "secondbrain_conversation_reconcile"} \
      ${lib.escapeShellArg "secondbrain_mutation_apply"} \
      ${lib.escapeShellArg "secondbrain_schedule_infer_apply"} \
      ${lib.escapeShellArg "secondbrain_mutation_propose"} \
      ${lib.escapeShellArg "secondbrain_review_list"} \
      ${lib.escapeShellArg "secondbrain_review_resolve"} \
      ${lib.escapeShellArg "secondbrain_structural_audit"} \
      ${lib.escapeShellArg "secondbrain_semantic_audit_prepare"} \
      ${lib.escapeShellArg "SecondBrain is the only durable semantic authority."} \
      ${lib.escapeShellArg "Answer ordinary questions"} \
      ${lib.escapeShellArg "Never inject the whole review queue"} \
      ${lib.escapeShellArg "Explicit user facts supported by TaskNotes"} \
      ${lib.escapeShellArg "with the owners returned by bounded"} \
      ${lib.escapeShellArg "active direct TaskNote"} \
      ${lib.escapeShellArg "actual completion date"} \
      ${lib.escapeShellArg "task.check-in"} \
      ${lib.escapeShellArg "provenance-matched model-authored cue"} \
      ${lib.escapeShellArg "latest explicit typed schedule touch"} \
      ${lib.escapeShellArg "Never create a receipt merely because an answer ended."} \
      ${lib.escapeShellArg "/home/jungblee/Projects/SecondBrain"} \
      ${lib.escapeShellArg "/home/jungblee/.local/state/secondbrain/orion-v1"} \
      ${lib.escapeShellArg "/home/jungblee/.local/share/t3code/workspaces/conversation"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$codex_config"; then
        echo "generated T3 Codex config is missing: $expected" >&2
        exit 1
      fi
    done

    # Check the typed values, independently of TOML's line wrapping.
    ${lib.getExe orion.pkgs.python3} - "$codex_config" <<'PY'
    import sys, tomllib
    with open(sys.argv[1], "rb") as stream:
        mcp = tomllib.load(stream)["mcp_servers"]["secondbrain"]
    assert mcp["args"] == [
        "mcp", "--vault-root", "/home/jungblee/Projects/SecondBrain",
        "--state-root", "/home/jungblee/.local/state/secondbrain/orion-v1",
        "--profile", "foreground",
    ], "foreground SecondBrain invocation drifted"
    assert mcp["enabled_tools"] == [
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
    ], "foreground SecondBrain tool allowlist drifted"
    PY

    for forbidden in \
      ${lib.escapeShellArg "For every fresh user conversation"} \
      ${lib.escapeShellArg "Before giving a substantive answer"} \
      ${lib.escapeShellArg "record exactly one reconciliation result"}; do
      if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$codex_config"; then
        echo "generated T3 adapter still forces all-turn bookkeeping: $forbidden" >&2
        exit 1
      fi
    done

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

    for candidate in "$unit" "$runner" "$prepare" "$pair" "$codex_config"; do
      for forbidden in \
        ${lib.escapeShellArg "/root"} \
        ${lib.escapeShellArg "npx"} \
        ${lib.escapeShellArg "@latest"} \
        ${lib.escapeShellArg "/libexec/t3code/"} \
        ${lib.escapeShellArg "service install"} \
        ${lib.escapeShellArg "self-update"} \
        ${lib.escapeShellArg "--host 0.0.0.0"} \
        ${lib.escapeShellArg "--tailscale"} \
        ${lib.escapeShellArg "secondbrain_audit_structural"} \
        ${lib.escapeShellArg "secondbrain_audit_semantic_prepare"}; do
        if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$candidate"; then
          echo "generated T3 runtime contains forbidden text: $forbidden" >&2
          exit 1
        fi
      done
    done

    touch "$out"
  '';

  t3-tailnet-ingress-contract = pkgs.runCommand "t3-tailnet-ingress-contract" { } ''
    launch_unit=${lib.escapeShellArg (toString t3TailnetLaunchUnit)}
    serve_unit=${lib.escapeShellArg (toString t3TailscaleServeUnit)}
    onboard=${
      lib.escapeShellArg (
        if t3TailnetOnboardPackage == null then
          throw "Orion does not install the T3 tailnet onboarding helper."
        else
          lib.getExe t3TailnetOnboardPackage
      )
    }

    for expected in \
      ${lib.escapeShellArg "WantedBy=multi-user.target"} \
      ${lib.escapeShellArg "After=systemd-tmpfiles-setup.service tailscaled.service"} \
      ${lib.escapeShellArg "Wants=tailscaled.service"} \
      ${lib.escapeShellArg "Type=simple"} \
      ${lib.escapeShellArg "User=jungblee"} \
      ${lib.escapeShellArg "Group=users"} \
      ${lib.escapeShellArg "WorkingDirectory=/home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "IPAddressDeny=any"} \
      ${lib.escapeShellArg "IPAddressAllow=127.0.0.0/8"} \
      ${lib.escapeShellArg "NoNewPrivileges=true"} \
      ${lib.escapeShellArg "ProtectHome=read-only"} \
      ${lib.escapeShellArg "ProtectSystem=strict"} \
      ${lib.escapeShellArg "ReadWritePaths=/home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "RuntimeDirectory=t3code-tailnet-launch"} \
      ${lib.escapeShellArg "RuntimeDirectoryMode=0700"} \
      ${lib.escapeShellArg "Restart=always"} \
      ${lib.escapeShellArg "UMask=0077"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$launch_unit"; then
        echo "generated T3 tailnet launch unit is missing: $expected" >&2
        exit 1
      fi
    done

    launch_command="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$launch_unit")"
    for expected in \
      ${lib.escapeShellArg " -I -B "} \
      ${lib.escapeShellArg "t3-tailnet-launch.py"} \
      ${lib.escapeShellArg "--listen-socket /run/t3code-tailnet-launch/launch.sock"} \
      ${lib.escapeShellArg "--t3-port 39773"} \
      ${lib.escapeShellArg "--t3-executable ${t3CodeExecutable}"} \
      ${lib.escapeShellArg "--base-dir /home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "--expected-node-name orion"}; do
      if ! printf '%s\n' "$launch_command" | ${pkgs.gnugrep}/bin/grep -Fq -- "$expected"; then
        echo "generated T3 tailnet broker command is missing: $expected" >&2
        exit 1
      fi
    done

    broker="$(printf '%s\n' "$launch_command" \
      | ${pkgs.gnused}/bin/sed -n 's|^[^ ]* -I -B \([^ ]*\) .*|\1|p')"
    if ! test -f "$broker"; then
      echo "generated T3 tailnet broker source is unavailable" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg "LOOPBACK = \"127.0.0.1\""} \
      ${lib.escapeShellArg "Tailscale-User-Login"} \
      ${lib.escapeShellArg "Tailscale-Headers-Info"} \
      ${lib.escapeShellArg "Tailscale-Funnel-Request"} \
      ${lib.escapeShellArg "browser-session-cookie"} \
      ${lib.escapeShellArg "auth"} \
      ${lib.escapeShellArg "pairing"} \
      ${lib.escapeShellArg "self.configuration.t3_executable"} \
      ${lib.escapeShellArg "PAIR_TTL = \"60s\""} \
      ${lib.escapeShellArg "Cache-Control"} \
      ${lib.escapeShellArg "no-store"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$broker"; then
        echo "T3 tailnet broker is missing: $expected" >&2
        exit 1
      fi
    done

    for forbidden in \
      ${lib.escapeShellArg "--node"} \
      ${lib.escapeShellArg "--t3-server"} \
      ${lib.escapeShellArg "--t3 "} \
      ${lib.escapeShellArg "/libexec/t3code/"}; do
      if printf '%s\n' "$launch_command" | ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" \
        || ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$broker"; then
        echo "T3 tailnet broker uses a private package entrypoint: $forbidden" >&2
        exit 1
      fi
    done

    for expected in \
      ${lib.escapeShellArg "WantedBy=multi-user.target"} \
      ${lib.escapeShellArg "After=tailscaled.service t3code-tailnet-launch.service"} \
      ${lib.escapeShellArg "Requires=tailscaled.service"} \
      ${lib.escapeShellArg "Wants=t3code-tailnet-launch.service"} \
      ${lib.escapeShellArg "ConditionPathExists=/var/lib/t3code-tailnet-ingress/onboarded-v1"} \
      ${lib.escapeShellArg "Type=oneshot"} \
      ${lib.escapeShellArg "RemainAfterExit=true"} \
      ${lib.escapeShellArg "Restart=on-failure"} \
      ${lib.escapeShellArg "NoNewPrivileges=true"} \
      ${lib.escapeShellArg "ProtectHome=true"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$serve_unit"; then
        echo "generated T3 Tailscale Serve unit is missing: $expected" >&2
        exit 1
      fi
    done

    serve_start="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$serve_unit")"
    serve_stop="$(${pkgs.gnused}/bin/sed -n 's/^ExecStop=//p' "$serve_unit")"
    for executable in "$serve_start" "$serve_stop" "$onboard"; do
      if ! test -x "$executable"; then
        echo "T3 Tailscale ingress references a missing executable" >&2
        exit 1
      fi
    done

    if test "$(${pkgs.gnugrep}/bin/grep -Fc -- 'serve --bg --yes' "$serve_start")" -ne 2; then
      echo "T3 Tailscale Serve start must own exactly two background handlers" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg "'--set-path=/' http://127.0.0.1:39773"} \
      ${lib.escapeShellArg "'--set-path=/launch' unix:/run/t3code-tailnet-launch/launch.sock"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$serve_start"; then
        echo "T3 Tailscale Serve start is missing: $expected" >&2
        exit 1
      fi
    done
    for expected in \
      ${lib.escapeShellArg "'--set-path=/launch' off"} \
      ${lib.escapeShellArg "'--set-path=/' off"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$serve_stop"; then
        echo "T3 Tailscale Serve stop is missing: $expected" >&2
        exit 1
      fi
    done

    for expected in \
      ${lib.escapeShellArg "must run as root"} \
      ${lib.escapeShellArg "marker=/var/lib/t3code-tailnet-ingress/onboarded-v1"} \
      ${lib.escapeShellArg "systemctl stop \"$serve_unit\""} \
      ${lib.escapeShellArg "wait --timeout=2m"} \
      ${lib.escapeShellArg "CertDomains"} \
      ${lib.escapeShellArg "install -m 0600 /dev/null \"$marker\""} \
      ${lib.escapeShellArg "serve status"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$onboard"; then
        echo "T3 tailnet onboarding helper is missing: $expected" >&2
        exit 1
      fi
    done

    for candidate in "$serve_start" "$serve_stop" "$onboard"; do
      for forbidden in \
        ${lib.escapeShellArg "funnel"} \
        ${lib.escapeShellArg "serve reset"} \
        ${lib.escapeShellArg "0.0.0.0"} \
        ${lib.escapeShellArg "--auth-key"} \
        ${lib.escapeShellArg "--ssh"} \
        ${lib.escapeShellArg "advertise-routes"} \
        ${lib.escapeShellArg "exit-node"}; do
        if ${pkgs.gnugrep}/bin/grep -Fqi -- "$forbidden" "$candidate"; then
          echo "T3 Tailscale ingress contains forbidden text: $forbidden" >&2
          exit 1
        fi
      done
    done

    touch "$out"
  '';

  t3-tailnet-launch-tests = pkgs.runCommand "t3-tailnet-launch-tests" { } ''
    export PYTHONDONTWRITEBYTECODE=1
    export T3_TAILNET_BROKER=${lib.escapeShellArg (toString t3TailnetBrokerTestSource)}
    ${lib.getExe pkgs.python3} -B ${lib.escapeShellArg (toString t3TailnetLaunchTestSource)}
    touch "$out"
  '';

  t3-native-profile-contract = pkgs.runCommand "t3-native-profile-contract" { } ''
    dist=${orionT3CodePackage.unwrapped}/libexec/t3code/apps/server/dist
    set -- "$dist"/binCli-*.mjs
    if [ "$#" -ne 1 ] || ! test -f "$1"; then
      echo "expected one CLI bundle in $dist" >&2
      exit 1
    fi
    ${lib.getExe pkgs.nodejs_24} ${./t3-native-profile-test.mjs} "$1"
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
