{
  codexPackage,
  t3CodePackage,
  agenixNixosModule,
  keyringEnrollment ? null,
}:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  orionContract = import ../secondbrain/contract.nix { inherit lib; };
  inherit (orionContract)
    userName
    homeDirectory
    vaultPath
    tasknotesSkill
    secondbrainExecutable
    secondbrainState
    t3State
    codexHome
    conversationWorkspace
    codexAuth
    ;
  stableSshAgentSocket = "${homeDirectory}/.ssh/auth_sock";
  t3Executable = lib.getExe t3CodePackage;
  listenPort = 39773;
  codexModel = "gpt-6.2-sol";
  codexReasoningEffort = "high";
  codexHomeRelative = lib.removePrefix "${homeDirectory}/" codexHome;

  # The cached package supplies a Nix headless shell. Retain foreign ELF
  # support for other downloaded tools without altering that package.
  # A global LD_LIBRARY_PATH would also affect Nix-packaged providers.
  browserLibraryPath = lib.makeLibraryPath (
    with pkgs;
    [
      alsa-lib
      at-spi2-core
      dbus
      expat
      fontconfig
      freetype
      glib
      libgbm
      libxkbcommon
      nspr
      nss
      stdenv.cc.cc
      systemd
      libx11
      libxcomposite
      libxdamage
      libxext
      libxfixes
      libxrandr
      libxcb
    ]
  );
  browserFonts = pkgs.makeFontsConf {
    fontDirectories = with pkgs; [
      dejavu_fonts
      noto-fonts-cjk-sans
      noto-fonts-color-emoji
    ];
    impureFontDirectories = [ ];
    includes = [ "${pkgs.fontconfig.out}/etc/fonts/conf.d" ];
  };

  # T3's worktree setup runner sends a POSIX completion sentinel to its PTY.
  # The human interactive Bash startup execs Nushell, which cannot parse it.
  # Keep only T3's terminal shell in Bash; project environments are explicit.
  t3Shell = pkgs.writeShellScriptBin "bash" ''
    exec ${lib.getExe pkgs.bashInteractive} --norc "$@"
  '';

  conversationTools = [
    "secondbrain_context"
    "secondbrain_activity_get"
    "secondbrain_activity_synthesis_apply"
    "secondbrain_conversation_open"
    "secondbrain_conversation_get"
    "secondbrain_conversation_list"
    "secondbrain_conversation_reconcile"
    "secondbrain_mutation_apply"
    "secondbrain_schedule_infer_apply"
    "secondbrain_mutation_propose"
    "secondbrain_review_list"
    "secondbrain_review_resolve"
    "secondbrain_structural_audit"
    "secondbrain_semantic_audit_prepare"
  ];

  codexConfig = (pkgs.formats.toml { }).generate "t3-orion-codex-config.toml" {
    approval_policy = "on-request";
    approvals_reviewer = "auto_review";
    check_for_update_on_startup = false;
    developer_instructions = builtins.readFile ./t3-conversation-adapter.md;
    model = codexModel;
    model_reasoning_effort = codexReasoningEffort;
    sandbox_mode = "workspace-write";

    features.tool_call_mcp_elicitation = false;

    projects.${conversationWorkspace}.trust_level = "trusted";

    mcp_servers.secondbrain = {
      command = secondbrainExecutable;
      args = [
        "mcp"
        "--vault-root"
        vaultPath
        "--state-root"
        secondbrainState
        "--profile"
        "foreground"
      ];
      default_tools_approval_mode = "approve";
      enabled_tools = conversationTools;
      required = false;
      startup_timeout_sec = 15;
      tool_timeout_sec = 120;
    };
  };

  # T3 keeps provider settings in mutable state under .providerInstances.
  # Reconcile only the policy keys owned here, remove retired top-level
  # .providers keys, and preserve unrelated presentation preferences.
  t3SettingsPolicy = pkgs.writeShellApplication {
    name = "t3-orion-prepare-runtime";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
    ];
    text = ''
      settings_dir=${lib.escapeShellArg "${t3State}/userdata"}
      settings_file="$settings_dir/settings.json"

      install -d -m 0700 "$settings_dir"
      temporary="$(mktemp "$settings_dir/.settings.json.XXXXXX")"
      trap 'rm -f "$temporary"' EXIT

      if test -e "$settings_file" || test -L "$settings_file"; then
        test -f "$settings_file"
        test ! -L "$settings_file"
        test -O "$settings_file"
        jq -e 'type == "object"' "$settings_file" >/dev/null
        input=("$settings_file")
      else
        input=(--null-input)
      fi

      jq \
        --arg codex ${lib.escapeShellArg (lib.getExe codexPackage)} \
        --arg codex_home ${lib.escapeShellArg codexHome} \
        --arg codex_model ${lib.escapeShellArg codexModel} \
        --arg codex_reasoning_effort ${lib.escapeShellArg codexReasoningEffort} \
        '((. // {}) | del(.providers)) * {
          enableProviderUpdateChecks: false,
          textGenerationModelSelection: {
            instanceId: "codex",
            model: $codex_model,
            options: [{ id: "reasoningEffort", value: $codex_reasoning_effort }]
          }
        } | .providerInstances = {
          codex: (
            ((.providerInstances.codex | select(.driver == "codex")) // {})
            | .driver = "codex"
            | .enabled = true
            | .config |= (
                (. // {})
                | del(.enabled)
                | .binaryPath = $codex
                | .homePath = $codex_home
                | .shadowHomePath = ""
                | .launchArgs = "--strict-config"
              )
          ),
          claudeAgent: (
            ((.providerInstances.claudeAgent | select(.driver == "claudeAgent")) // {})
            | .driver = "claudeAgent"
            | .enabled = false
            | .config |= (. // {})
          )
        }' "''${input[@]}" >"$temporary"

      chmod 0600 "$temporary"
      mv -f "$temporary" "$settings_file"
      trap - EXIT

      # The pinned CLI has no project-list command. Its exact already-exists
      # result is the only idempotent success alternative to a new Project.
      project_output="$(mktemp "$settings_dir/.project-add.XXXXXX")"
      trap 'rm -f "$project_output"' EXIT
      if ! ${lib.escapeShellArg t3Executable} \
        --log-level warn \
        project add \
        --base-dir ${lib.escapeShellArg t3State} \
        --title Conversation \
        ${lib.escapeShellArg conversationWorkspace} \
        >"$project_output" 2>&1; then
        if ! grep -Fq -- \
          ${lib.escapeShellArg "An active project already exists for '${conversationWorkspace}'."} \
          "$project_output"; then
          cat "$project_output" >&2
          exit 1
        fi
      fi
      rm -f "$project_output"
      trap - EXIT
    '';
  };

  providerPath = lib.makeBinPath [
    codexPackage
    pkgs.bashInteractive
    pkgs.coreutils
    pkgs.curl
    pkgs.direnv
    pkgs.findutils
    pkgs.gawk
    pkgs.gh
    pkgs.git
    pkgs.glibc.bin
    pkgs.gnugrep
    pkgs.gnused
    pkgs.gnutar
    pkgs.gzip
    pkgs.jq
    pkgs.jujutsu
    pkgs.mise
    pkgs.nix
    pkgs.openssh
    pkgs.procps
    pkgs.python3
    pkgs.ripgrep
    pkgs.tailscale
    pkgs.unzip
    pkgs.util-linux
    pkgs.which
    pkgs.xz
  ];

  secondbrainPreflight = pkgs.writeShellApplication {
    name = "t3-orion-secondbrain-preflight";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.jq
    ];
    text = ''
      for private_directory in \
        ${lib.escapeShellArg t3State} \
        ${lib.escapeShellArg codexHome} \
        ${lib.escapeShellArg secondbrainState} \
        ${lib.escapeShellArg conversationWorkspace}; do
        test -d "$private_directory"
        test ! -L "$private_directory"
        test "$(stat -c '%U:%a' "$private_directory")" = ${lib.escapeShellArg "${userName}:700"}
      done

      test -x ${lib.escapeShellArg secondbrainExecutable}
      test -f ${lib.escapeShellArg codexAuth}
      test ! -L ${lib.escapeShellArg codexAuth}
      test -s ${lib.escapeShellArg codexAuth}
      test "$(stat -c '%U:%a' ${lib.escapeShellArg codexAuth})" = ${lib.escapeShellArg "${userName}:600"}
      jq -e 'type == "object"' ${lib.escapeShellArg codexAuth} >/dev/null
      # Codex validates strict config on App Server startup and exits
      # cleanly on stdin EOF without creating a conversation or making an API call.
      HOME=${lib.escapeShellArg homeDirectory} \
        CODEX_HOME=${lib.escapeShellArg codexHome} \
        ${lib.getExe codexPackage} --strict-config app-server --listen stdio:// \
        </dev/null >/dev/null

      ${orionContract.checkBlobHelper}
      ${orionContract.mkCheckBlobLines orionContract.t3Blobs}
    '';
  };

  desktop = import ./t3-desktop.nix {
    inherit
      pkgs
      lib
      t3CodePackage
      t3State
      listenPort
      ;
    keyringPasswordFile =
      if keyringEnrollment == null then null else config.age.secrets.t3-login-keyring.path;
  };

  t3Runner = pkgs.writeShellScript "t3-orion" ''
    export HOME=${lib.escapeShellArg homeDirectory}
    export CODEX_HOME=${lib.escapeShellArg codexHome}
    export T3CODE_HOME=${lib.escapeShellArg t3State}
    export T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false
    export SSH_AUTH_SOCK=${lib.escapeShellArg stableSshAgentSocket}
    export PATH=${lib.escapeShellArg providerPath}
    export PYTHONUTF8=1
    export SHELL=${lib.escapeShellArg (lib.getExe t3Shell)}
    export NIX_LD=${lib.escapeShellArg pkgs.stdenv.cc.bintools.dynamicLinker}
    export NIX_LD_LIBRARY_PATH=${lib.escapeShellArg browserLibraryPath}
    export FONTCONFIG_FILE=${lib.escapeShellArg (toString browserFonts)}
    export T3CODE_SERVER_BROWSER_SANDBOX=1

    ${lib.getExe desktop.waitForKeyring} || exit 78
    export XDG_CONFIG_HOME=${lib.escapeShellArg "${homeDirectory}/.config"}
    export T3CODE_PORT=${toString listenPort}
    export T3CODE_CLOUDFLARED_PATH=${lib.escapeShellArg (lib.getExe pkgs.cloudflared)}
    export LD_LIBRARY_PATH=${lib.escapeShellArg desktop.libraryPath}
    exec ${lib.getExe' desktop.package "t3code-desktop"} --password-store=gnome-libsecret
  '';

  t3Pair = pkgs.writeShellApplication {
    name = "t3-orion-pair";
    text = ''
      umask 0077
      exec ${lib.escapeShellArg t3Executable} \
        --log-level warn \
        auth pairing create \
        --base-dir ${lib.escapeShellArg t3State} \
        --ttl 15m "$@"
    '';
  };
  hostSetupT3Pair = pkgs.writeShellApplication {
    name = "host-setup-t3-pair";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
            # host-setup: Create a temporary T3 Code pairing link for Orion recovery access
            t3_pair_bin=${lib.escapeShellArg (lib.getExe t3Pair)}
            t3_bin=${lib.escapeShellArg t3Executable}
            t3_state=${lib.escapeShellArg t3State}
            listen_port=${toString listenPort}

            usage() {
              cat <<EOF
      Usage: host-setup-t3-pair [--status] [<t3-orion-pair args...>]

      Create a 15-minute T3 Code pairing token/URL for Orion (default --base-url
      http://127.0.0.1:$listen_port), or inspect service and tunnel status.

      Options:
        --status    Inspect t3code user unit, Connect tunnel status, and forward hint
        -h, --help  Show this help and SSH port-forwarding instructions

      Recovery pairing steps:
        1. From client: ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:$listen_port:127.0.0.1:$listen_port orion
        2. On Orion:    host-setup-t3-pair
        3. Open the returned URL in the client while the SSH forward is active.
        (If rebooted without auto-unlock: run t3-orion-unlock-keyring over SSH first.)
      EOF
            }

            if [[ $# -gt 0 ]]; then
              case "$1" in
                -h|--help)
                  usage
                  exit 0
                  ;;
                --status)
                  if command -v systemctl >/dev/null 2>&1; then
                    systemctl --user status t3code.service --no-pager || true
                  fi
                  "$t3_bin" connect status --base-dir "$t3_state" || true
                  printf '\nSSH forward command from workstation:\n'
                  printf '  ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:%s:127.0.0.1:%s orion\n' "$listen_port" "$listen_port"
                  exit 0
                  ;;
              esac
            fi

            has_base_url=false
            for arg in "$@"; do
              case "$arg" in
                --base-url|--base-url=*)
                  has_base_url=true
                  break
                  ;;
              esac
            done

            printf 'Ensure SSH forwarding is open on your client if pairing remotely:\n'
            printf '  ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:%s:127.0.0.1:%s orion\n\n' "$listen_port" "$listen_port"

            if [[ "$has_base_url" == "true" ]]; then
              exec "$t3_pair_bin" "$@"
            else
              exec "$t3_pair_bin" --base-url "http://127.0.0.1:$listen_port" "$@"
            fi
    '';
  };
in
{
  imports = [ agenixNixosModule ];

  # Only the existing keyring's bootstrap password is provisioned here.
  # T3 keeps ownership of its changing tokens, cookies and database.
  age.secrets = lib.optionalAttrs (keyringEnrollment != null) {
    t3-login-keyring = {
      file = keyringEnrollment.file;
      owner = userName;
      group = config.users.users.${userName}.group;
      mode = "0400";
    };
  };

  # Connect uses an outbound tunnel; SSH forwards this loopback endpoint.
  # Neither access path needs a direct network listener or firewall opening.
  assertions = [
    {
      assertion =
        keyringEnrollment == null || builtins.any (lib.hasPrefix "age1") keyringEnrollment.recipients;
      message = "Orion's automatic keyring unlock requires an independent administrator age recovery recipient.";
    }
    {
      assertion = builtins.all (
        scope:
        !(builtins.elem listenPort (scope.allowedTCPPorts or [ ]))
        && !(builtins.any (range: range.from <= listenPort && listenPort <= range.to) (
          scope.allowedTCPPortRanges or [ ]
        ))
      ) ([ config.networking.firewall ] ++ builtins.attrValues config.networking.firewall.interfaces);
      message = "Orion's T3 port must remain closed; Connect and SSH use its loopback backend.";
    }
  ];

  # Small review/build targets; none activates the graphical session or T3.
  system.build.t3OrionSessionDesktop = desktop.package;
  system.build.t3OrionKeyringUnlock = desktop.unlockKeyring;
  system.build.t3OrionSession = pkgs.linkFarm "t3-orion-session-preparation" [
    {
      name = "desktop";
      path = desktop.package;
    }
    {
      name = "runner";
      path = t3Runner;
    }
    {
      name = "prepare";
      path = desktop.prepare;
    }
    {
      name = "wait-for-keyring";
      path = desktop.waitForKeyring;
    }
  ];

  home-manager.users.${userName} =
    { config, ... }:
    {
      home.file = {
        "${codexHomeRelative}/auth.json".source = config.lib.file.mkOutOfStoreSymlink codexAuth;
        "${codexHomeRelative}/config.toml".source = codexConfig;
        "${codexHomeRelative}/skills/tasknotes".source = config.lib.file.mkOutOfStoreSymlink tasknotesSkill;
      };

      home.packages = [
        t3CodePackage
        t3Pair
        hostSetupT3Pair
        desktop.unlockKeyring
      ];

      xdg.mimeApps = {
        enable = true;
        defaultApplications."x-scheme-handler/t3code" = [ "com.t3tools.T3Code.desktop" ];
      };

      systemd.user.tmpfiles.rules = [
        "d ${t3State} 0700 - - -"
        "d ${codexHome} 0700 - - -"
        "d ${secondbrainState} 0700 - - -"
        "d ${conversationWorkspace} 0700 - - -"
      ];

      systemd.user.services.t3code = {
        Unit = {
          Description = "T3 Code conversation surface on Orion";
          ConditionFileIsExecutable = secondbrainExecutable;
          ConditionPathExists = codexAuth;
          StartLimitIntervalSec = 300;
          StartLimitBurst = 5;
          ConditionEnvironment = "DISPLAY";
          After = [ "graphical-session-pre.target" ];
          PartOf = [ "graphical-session.target" ];
        };

        Service = {
          Type = "simple";
          ExecStartPre = [
            (lib.getExe desktop.prepare)
            (lib.getExe secondbrainPreflight)
            (lib.getExe t3SettingsPolicy)
          ];
          ExecStart = t3Runner;
          WorkingDirectory = conversationWorkspace;
          Restart = "always";
          RestartSec = 5;
          # Invalid bootstrap credentials require repair, not repeated attempts.
          RestartPreventExitStatus = [ 78 ];
          TimeoutStopSec = 45;
          # Let Electron finish its asynchronous shutdown before signalling its
          # helpers. Killing the zygotes with the main process makes Chromium
          # try to restart its GPU process and abort with SIGTRAP. mixed keeps
          # systemd's final cleanup of remaining unit processes.
          KillMode = "mixed";
          UMask = "0077";

          # File-system namespace hardening in a per-user unit implicitly
          # enables PrivateUsers. That hides UID 0 behind the overflow UID,
          # so OpenSSH rejects root-owned NixOS ssh_config includes as having
          # a bad owner. Codex owns command sandboxing; keep this parent
          # service in the host user namespace.
          LockPersonality = true;
          NoNewPrivileges = true;
          RestrictSUIDSGID = true;
        };

        Install.WantedBy = [ "graphical-session.target" ];
      };
    };
}
