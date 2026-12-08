{
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  t3CodePackage,
  agenixNixosModule,
  extraPathPackages ? [ ],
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
    tasknotesSkill
    secondbrainExecutable
    secondbrainState
    t3State
    codexHome
    codexHomeRelative
    conversationWorkspace
    codexAuth
    mkSecondbrainMcpServer
    ;
  stableSshAgentSocket = "${homeDirectory}/.ssh/auth_sock";
  t3Executable = lib.getExe t3CodePackage;
  listenPort = 39773;
  codexModel = "gpt-6.2-sol";
  codexReasoningEffort = "high";
  keyringSecretFile = ./login-keyring.age;
  keyringRecipients = (import ./agenix-rules.nix)."login-keyring.age".publicKeys;

  t3Setup = import ../../../profiles/t3-setup.nix {
    inherit
      lib
      pkgs
      t3CodePackage
      t3State
      listenPort
      userName
      ;
    hostName = "orion";
  };

  # Only libsecret from T3's cached closure; no host libc/glib injection.
  libsecretPackage = lib.findFirst (
    p: lib.getName p == "libsecret"
  ) (throw "The cached desktop must declare libsecret.") t3CodePackage.unwrapped.buildInputs;
  libsecretLibraryPath = "${libsecretPackage.out}/lib";
  unlockKeyringPython = pkgs.python3.withPackages (packages: [ packages.pygobject3 ]);

  unlockKeyring = pkgs.writeShellApplication {
    name = "t3-orion-unlock-keyring";
    text = ''
      exec ${lib.getExe unlockKeyringPython} ${./unlock-keyring.py} "$@"
    '';
  };

  desktopPrepare = pkgs.writeShellApplication {
    name = "t3-orion-desktop-prepare";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.iproute2
      pkgs.jq
    ];
    text = ''
      # Refuse a second owner before touching mutable settings.
      listeners="$(ss -H -ltn 'sport = :${toString listenPort}')"
      if test -n "$listeners"; then
        echo 'The Orion backend port is occupied; do not start a second owner.' >&2
        exit 1
      fi
      directory=${lib.escapeShellArg "${t3State}/userdata"}
      install -d -m 0700 "$directory"
      ${t3Setup.writeCheckedJsonFile}
      write_checked_json_file "$directory/desktop-settings.json" \
        '(. // {}) * {
          localEnvironmentEnabled: true, linuxPasswordStore: "gnome-libsecret",
          serverExposureMode: "local-only", tailscaleServeEnabled: false
        }'
    '';
  };

  waitForKeyring = pkgs.writeShellApplication {
    name = "t3-orion-wait-for-keyring";
    text = ''
      exec ${lib.getExe unlockKeyring} ${lib.escapeShellArg config.age.secrets.t3-login-keyring.path}
    '';
  };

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

    mcp_servers.secondbrain = mkSecondbrainMcpServer {
      profile = "foreground";
      required = false;
      enabledTools = conversationTools;
    };
  };

  # Reconcile Orion's mutable T3 settings: enforce the three pinned fleet
  # provider instances (dropping rogue entries and retired top-level .providers
  # keys) while preserving unrelated user preferences, and ensure the
  # Conversation project exists.
  t3SettingsPolicy = pkgs.writeShellApplication {
    name = "t3-orion-prepare-runtime";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      settings_dir=${lib.escapeShellArg "${t3State}/userdata"}
      settings_file="$settings_dir/settings.json"

      install -d -m 0700 "$settings_dir"
      ${t3Setup.writeCheckedJsonFile}

      ${t3Setup.mkReconcileProviderSettingsCmd {
        settingsVar = "$settings_file";
        inherit
          codexPackage
          antigravityPackage
          claudeCodePackage
          ;
        replaceInstances = true;
        topLevelOverlay = {
          textGenerationModelSelection = {
            instanceId = "codex";
            model = codexModel;
            options = [
              {
                id = "reasoningEffort";
                value = codexReasoningEffort;
              }
            ];
          };
        };
        codexConfigOverlay = {
          homePath = codexHome;
          shadowHomePath = "";
          launchArgs = "--strict-config";
        };
      }}

      # The pinned CLI has no project-list command. Its exact already-exists
      # result is the only idempotent success alternative to a new Project.
      project_output=""
      expected_exists=${lib.escapeShellArg "An active project already exists for '${conversationWorkspace}'."}
      if ! project_output="$(${lib.escapeShellArg t3Executable} \
        --log-level warn \
        project add \
        --base-dir ${lib.escapeShellArg t3State} \
        --title Conversation \
        ${lib.escapeShellArg conversationWorkspace} 2>&1)"; then
        if [[ "$project_output" != *"$expected_exists"* ]]; then
          printf '%s\n' "$project_output" >&2
          exit 1
        fi
      fi
    '';
  };

  providerPath = lib.makeBinPath (
    [
      codexPackage
      antigravityPackage
      claudeCodePackage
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
    ]
    ++ extraPathPackages
  );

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

  t3Runner = pkgs.writeShellApplication {
    name = "t3-orion";
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export CODEX_HOME=${lib.escapeShellArg codexHome}
      export T3CODE_HOME=${lib.escapeShellArg t3State}
      export T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false
      export SSH_AUTH_SOCK=${lib.escapeShellArg stableSshAgentSocket}
      export PATH=${lib.escapeShellArg providerPath}
      export PYTHONUTF8=1
      export SHELL=${lib.escapeShellArg (lib.getExe t3Setup.shell)}
      export NIX_LD=${lib.escapeShellArg pkgs.stdenv.cc.bintools.dynamicLinker}
      export NIX_LD_LIBRARY_PATH=${lib.escapeShellArg browserLibraryPath}
      export FONTCONFIG_FILE=${lib.escapeShellArg (toString browserFonts)}
      export T3CODE_SERVER_BROWSER_SANDBOX=1

      ${lib.getExe waitForKeyring} || exit $?
      export XDG_CONFIG_HOME=${lib.escapeShellArg "${homeDirectory}/.config"}
      export T3CODE_PORT=${toString listenPort}
      export T3CODE_CLOUDFLARED_PATH=${lib.escapeShellArg t3Setup.cloudflaredPath}
      export LD_LIBRARY_PATH=${lib.escapeShellArg libsecretLibraryPath}
      exec ${lib.getExe' t3CodePackage.desktop "t3code-desktop"} --password-store=gnome-libsecret
    '';
  };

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
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    runtimeEnv = {
      T3_PAIR_BIN = lib.getExe t3Pair;
      T3_BIN = t3Executable;
      T3_STATE = t3State;
      LISTEN_PORT = toString listenPort;
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-t3-pair.sh;
  };
in
{
  imports = [ agenixNixosModule ];

  # Only the existing keyring's bootstrap password is provisioned here.
  # T3 keeps ownership of its changing tokens, cookies and database.
  age.secrets.t3-login-keyring = {
    file = keyringSecretFile;
    owner = userName;
    group = config.users.users.${userName}.group;
    mode = "0400";
  };

  services.caddy.virtualHosts = t3Setup.caddyVirtualHosts;

  # Caddy proxies t3.orion.tailscale.jungbl33.com to 127.0.0.1:39773, Connect
  # uses an outbound tunnel, and SSH forwards loopback; never open the port directly.
  assertions = [
    {
      assertion = builtins.any (lib.hasPrefix "age1") keyringRecipients;
      message = "Orion's automatic keyring unlock requires an independent administrator age recovery recipient.";
    }
    (t3Setup.mkClosedPortAssertion config "Orion's T3 port must remain closed; Connect, Caddy, and SSH use its loopback backend.")
  ];

  # Build targets consumed by contract tests (checks/t3.nix) to verify session
  # scripts and keyring unlock without building Orion's full system toplevel.
  system.build.t3OrionSessionDesktop = t3CodePackage.desktop;
  system.build.t3OrionKeyringUnlock = unlockKeyring;
  system.build.t3OrionSession = pkgs.linkFarm "t3-orion-session-preparation" [
    {
      name = "desktop";
      path = t3CodePackage.desktop;
    }
    {
      name = "runner";
      path = t3Runner;
    }
    {
      name = "prepare";
      path = desktopPrepare;
    }
    {
      name = "wait-for-keyring";
      path = waitForKeyring;
    }
  ];

  home-manager.users.${userName} =
    { config, ... }:
    {
      home.file = {
        "${codexHomeRelative}/AGENTS.md".source = ../../../home/agent-reply-policy.md;
        "${codexHomeRelative}/auth.json".source = config.lib.file.mkOutOfStoreSymlink codexAuth;
        "${codexHomeRelative}/config.toml".source = codexConfig;
        "${codexHomeRelative}/skills/tasknotes".source = config.lib.file.mkOutOfStoreSymlink tasknotesSkill;
      };

      home.packages = [
        t3CodePackage
        t3Pair
        hostSetupT3Pair
        unlockKeyring
      ]
      ++ t3Setup.packages;

      home.sessionVariables = t3Setup.sessionVariables;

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
            (lib.getExe desktopPrepare)
            (lib.getExe secondbrainPreflight)
            (lib.getExe t3SettingsPolicy)
          ];
          ExecStart = lib.getExe t3Runner;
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
