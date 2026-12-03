{
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  t3CodePackage,
  userName,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hostName = config.networking.hostName;
  homeDirectory = "/home/${userName}";
  t3State = "${homeDirectory}/.t3";
  listenPort = 3773;
  t3Executable = lib.getExe t3CodePackage;
  peers = builtins.filter (h: h != hostName) [
    "orion"
    "neumann"
    "torvalds"
    "turing"
  ];

  # T3's worktree setup runner sends a POSIX completion sentinel to its PTY.
  # Keep T3's non-interactive shell in Bash so user shell rc hooks do not hijack it.
  t3Shell = pkgs.writeShellScriptBin "bash" ''
    exec ${lib.getExe pkgs.bashInteractive} --norc "$@"
  '';

  t3WorkstationPrepare = pkgs.writeShellApplication {
    name = "t3-workstation-prepare-runtime";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      settings_dir=${lib.escapeShellArg "${t3State}/userdata"}
      settings_file="$settings_dir/settings.json"
      desktop_settings_file="$settings_dir/desktop-settings.json"

      install -d -m 0700 "$settings_dir"
      tmp_settings=""
      tmp_desktop=""
      trap 'rm -f "$tmp_settings" "$tmp_desktop"' EXIT

      if test -e "$settings_file" || test -L "$settings_file"; then
        test -f "$settings_file"
        test ! -L "$settings_file"
        test -O "$settings_file"
        jq -e 'type == "object"' "$settings_file" >/dev/null
        input=("$settings_file")
      else
        input=(--null-input)
      fi

      tmp_settings="$(mktemp "$settings_dir/.settings.json.XXXXXX")"
      jq \
        --arg codex ${lib.escapeShellArg (lib.getExe codexPackage)} \
        --arg agy ${lib.escapeShellArg (lib.getExe antigravityPackage)} \
        --arg claude ${lib.escapeShellArg (lib.getExe claudeCodePackage)} \
        '((. // {}) | del(.providers)) * {
          enableProviderUpdateChecks: false
        } | .providerInstances = ((.providerInstances // {}) * {
          codex: (
            ((.providerInstances.codex | select(.driver == "codex")) // {})
            | .driver = "codex"
            | .enabled = true
            | .config |= ((. // {}) | del(.enabled) | .binaryPath = $codex)
          ),
          antigravity: (
            ((.providerInstances.antigravity | select(.driver == "antigravity")) // {})
            | .driver = "antigravity"
            | .enabled = true
            | .config |= ((. // {}) | del(.enabled) | .binaryPath = $agy)
          ),
          claudeAgent: (
            ((.providerInstances.claudeAgent | select(.driver == "claudeAgent")) // {})
            | .driver = "claudeAgent"
            | .enabled = true
            | .config |= ((. // {}) | del(.enabled) | .binaryPath = $claude)
          )
        })' "''${input[@]}" >"$tmp_settings"

      chmod 0600 "$tmp_settings"
      mv -f "$tmp_settings" "$settings_file"
      tmp_settings=""

      if test -e "$desktop_settings_file" || test -L "$desktop_settings_file"; then
        test -f "$desktop_settings_file"
        test ! -L "$desktop_settings_file"
        test -O "$desktop_settings_file"
        jq -e 'type == "object"' "$desktop_settings_file" >/dev/null
        desktop_input=("$desktop_settings_file")
      else
        desktop_input=(--null-input)
      fi

      tmp_desktop="$(mktemp "$settings_dir/.desktop-settings.json.XXXXXX")"
      jq '(. // {}) * {
        localEnvironmentEnabled: false,
        serverExposureMode: "local-only",
        tailscaleServeEnabled: false
      }' "''${desktop_input[@]}" >"$tmp_desktop"

      chmod 0600 "$tmp_desktop"
      mv -f "$tmp_desktop" "$desktop_settings_file"
      tmp_desktop=""
      trap - EXIT
    '';
  };

  hostSetupT3Link = pkgs.writeShellApplication {
    name = "host-setup-t3-link";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.iproute2
      pkgs.jq
      pkgs.openssh
      pkgs.systemd
    ];
    runtimeEnv = {
      T3_BIN = t3Executable;
      T3_STATE = t3State;
      LOCAL_PORT = toString listenPort;
      HOST_NAME = hostName;
      SELF_URL = "https://t3.${hostName}.tailscale.jungbl33.com";
      PEERS = lib.concatStringsSep " " peers;
      USER_NAME = userName;
    };
    text = builtins.readFile ../../profiles/host-setup-t3-link.sh;
  };

  hostSetupT3Connect = pkgs.writeShellApplication {
    name = "host-setup-t3-connect";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.systemd
    ];
    runtimeEnv = {
      T3_BIN = t3Executable;
      T3_STATE = t3State;
      T3CODE_CLOUDFLARED_PATH = lib.getExe pkgs.cloudflared;
      HOST_NAME = hostName;
      USER_NAME = userName;
    };
    text = builtins.readFile ../../profiles/host-setup-t3-connect.sh;
  };
in
{
  # Keep the workstation user manager running across lock/logout/boot so peer
  # T3 environment links over Tailscale HTTPS remain reachable continuously.
  users.users.${userName}.linger = true;

  # Caddy proxies t3.<host>.tailscale.jungbl33.com to 127.0.0.1:3773; never open
  # the loopback T3 port directly in any firewall scope.
  assertions = [
    {
      assertion = builtins.all (
        scope:
        !(builtins.elem listenPort (scope.allowedTCPPorts or [ ]))
        && !(builtins.any (range: range.from <= listenPort && listenPort <= range.to) (
          scope.allowedTCPPortRanges or [ ]
        ))
      ) ([ config.networking.firewall ] ++ builtins.attrValues config.networking.firewall.interfaces);
      message = "Workstation T3 loopback port must remain closed; Caddy proxies it over Tailscale HTTPS.";
    }
  ];

  home-manager.users.${userName} = {
    home.packages = [
      t3CodePackage
      hostSetupT3Link
      hostSetupT3Connect
    ];

    home.sessionVariables.T3CODE_CLOUDFLARED_PATH = lib.getExe pkgs.cloudflared;

    systemd.user.tmpfiles.rules = [
      "d ${t3State} 0700 - - -"
    ];

    systemd.user.services.t3code = {
      Unit = {
        Description = "T3 Code loopback backend on workstation";
        After = [ "network-online.target" ];
      };

      Service = {
        Type = "simple";
        ExecStartPre = lib.getExe t3WorkstationPrepare;
        ExecStart = "${t3Executable} serve --host 127.0.0.1 --port ${toString listenPort} --base-dir ${t3State}";
        Environment = [
          "T3CODE_HOME=${t3State}"
          "T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false"
          "T3CODE_CLOUDFLARED_PATH=${lib.getExe pkgs.cloudflared}"
          "SSH_AUTH_SOCK=${homeDirectory}/.1password/agent.sock"
          "SHELL=${lib.getExe t3Shell}"
          "PATH=${homeDirectory}/.local/bin:/run/wrappers/bin:/etc/profiles/per-user/${userName}/bin:/run/current-system/sw/bin"
        ];
        WorkingDirectory = homeDirectory;
        Restart = "on-failure";
        RestartSec = 5;
        UMask = "0077";

        # Avoid user namespaces (PrivateUsers / PrivateTmp / ProtectKernel*) so
        # OpenSSH sees root-owned /nix/store SSH config includes cleanly.
        LockPersonality = true;
        NoNewPrivileges = true;
        RestrictSUIDSGID = true;
      };

      Install.WantedBy = [ "default.target" ];
    };
  };
}
