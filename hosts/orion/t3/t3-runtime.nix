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
  userName = "jungblee";
  homeDirectory = "/home/${userName}";
  t3StateRelative = ".local/state/t3code/orion";
  codexHomeRelative = ".local/state/codex/t3-orion";
  t3State = "${homeDirectory}/${t3StateRelative}";
  codexHome = "${homeDirectory}/${codexHomeRelative}";
  codexAuth = "${homeDirectory}/.codex/auth.json";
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

  codexConfig = (pkgs.formats.toml { }).generate "t3-orion-codex-config.toml" {
    approval_policy = "on-request";
    approvals_reviewer = "auto_review";
    check_for_update_on_startup = false;
    model = codexModel;
    model_reasoning_effort = codexReasoningEffort;
    sandbox_mode = "workspace-write";
  };

  # Reconcile Orion's mutable T3 settings only after preflight verifies the
  # backend port and private state roots: enforce the three pinned fleet
  # provider instances (dropping rogue entries and retired top-level .providers
  # keys) and Orion's desktop-settings policy while preserving unrelated prefs.
  t3PrepareRuntime = t3Setup.mkPrepareRuntimeScript {
    name = "t3-orion-prepare-runtime";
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
    desktopSettingsOverlay = {
      localEnvironmentEnabled = true;
      linuxPasswordStore = "gnome-libsecret";
    };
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

  t3Preflight = pkgs.writeShellApplication {
    name = "t3-orion-preflight";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.iproute2
      pkgs.jq
    ];
    text = ''
      # Refuse a second owner and validate private state roots before any settings write.
      listeners="$(ss -H -ltn 'sport = :${toString listenPort}')"
      if test -n "$listeners"; then
        echo 'The Orion backend port is occupied; do not start a second owner.' >&2
        exit 1
      fi

      for private_directory in \
        ${lib.escapeShellArg t3State} \
        ${lib.escapeShellArg codexHome}; do
        test -d "$private_directory"
        test ! -L "$private_directory"
        test "$(stat -c '%U:%a' "$private_directory")" = ${lib.escapeShellArg "${userName}:700"}
      done

      test -f ${lib.escapeShellArg codexAuth}
      test ! -L ${lib.escapeShellArg codexAuth}
      test -s ${lib.escapeShellArg codexAuth}
      test "$(stat -c '%U:%a' ${lib.escapeShellArg codexAuth})" = ${lib.escapeShellArg "${userName}:600"}
      jq -es 'length == 1 and (.[0] | type == "object")' ${lib.escapeShellArg codexAuth} >/dev/null
      # Codex validates strict config on App Server startup and exits
      # cleanly on stdin EOF without creating a conversation or making an API call.
      HOME=${lib.escapeShellArg homeDirectory} \
        CODEX_HOME=${lib.escapeShellArg codexHome} \
        ${lib.getExe codexPackage} --strict-config app-server --listen stdio:// \
        </dev/null >/dev/null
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

      ${lib.getExe unlockKeyring} ${lib.escapeShellArg config.age.secrets.t3-login-keyring.path} || exit $?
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
  assertions =
    let
      recoveryKey = import ../../../profiles/recovery-key.nix;
    in
    [
      {
        assertion =
          builtins.any recoveryKey.isSshEd25519Recipient keyringRecipients
          && builtins.elem recoveryKey.recipient keyringRecipients;
        message = "Orion's automatic keyring unlock requires the Orion SSH host key and administrator age recovery recipient.";
      }
      (t3Setup.mkClosedPortAssertion config "Orion's T3 port must remain closed; Connect, Caddy, and SSH use its loopback backend.")
    ];

  hjem.users.${userName} = {
    xdg.state.files = {
      "t3code/orion" = {
        type = "directory";
        permissions = "700";
      };
      "codex/t3-orion" = {
        type = "directory";
        permissions = "700";
      };
      "codex/t3-orion/AGENTS.md".source = ../../../home/agent-reply-policy.md;
      "codex/t3-orion/config.toml".source = codexConfig;
      # Keep the symlink indirection in the Nix store so fresh hosts can link
      # before `codex login` creates the live file, while runtime reads resolve
      # directly to the user-owned ~/.codex/auth.json outside the store.
      "codex/t3-orion/auth.json" = {
        source = pkgs.runCommandLocal "t3-orion-codex-auth-link" { } ''
          ln -s ${lib.escapeShellArg codexAuth} "$out"
        '';
        followSymlinks = false;
      };
    };

    packages = [
      t3CodePackage
      t3Pair
      hostSetupT3Pair
      unlockKeyring
    ]
    ++ t3Setup.packages;

    environment.sessionVariables = t3Setup.sessionVariables;

    xdg.mime-apps.default-applications."x-scheme-handler/t3code" = [ "com.t3tools.T3Code.desktop" ];

    systemd.services.t3code = {
      description = "T3 Code service on Orion";
      after = [ "graphical-session-pre.target" ];
      partOf = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      unitConfig = {
        ConditionPathExists = codexAuth;
        ConditionEnvironment = "DISPLAY";
        StartLimitIntervalSec = 300;
        StartLimitBurst = 5;
      };
      serviceConfig = {
        Type = "simple";
        ExecStartPre = [
          (lib.getExe t3Preflight)
          (lib.getExe t3PrepareRuntime)
        ];
        ExecStart = lib.getExe t3Runner;
        WorkingDirectory = homeDirectory;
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
    };
  };
}
