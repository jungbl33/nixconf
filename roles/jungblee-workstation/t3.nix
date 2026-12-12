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

  t3Setup = import ../../profiles/t3-setup.nix {
    inherit
      lib
      pkgs
      t3CodePackage
      t3State
      listenPort
      hostName
      userName
      ;
  };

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
      ${t3Setup.writeCheckedJsonFile}

      # $codex, $agy, and $claude are jq --arg variables, not shell expansions.
      # shellcheck disable=SC2016
      write_checked_json_file "$settings_file" \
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
        })'

      write_checked_json_file "$desktop_settings_file" \
        '(. // {}) * {
          localEnvironmentEnabled: false,
          serverExposureMode: "local-only",
          tailscaleServeEnabled: false
        }'
    '';
  };
in
{
  # Keep the workstation user manager running across lock/logout/boot so peer
  # T3 environment links over Tailscale HTTPS remain reachable continuously.
  users.users.${userName}.linger = true;

  # Caddy proxies t3.<host>.tailscale.jungbl33.com to 127.0.0.1:3773; never open
  # the loopback T3 port directly in any firewall scope.
  assertions = [
    (t3Setup.mkClosedPortAssertion config "Workstation T3 loopback port must remain closed; Caddy proxies it over Tailscale HTTPS.")
  ];

  home-manager.users.${userName} = {
    home.packages = [
      t3CodePackage
    ]
    ++ t3Setup.packages;

    home.sessionVariables = t3Setup.sessionVariables;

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
          "T3CODE_CLOUDFLARED_PATH=${t3Setup.cloudflaredPath}"
          "SSH_AUTH_SOCK=${homeDirectory}/.1password/agent.sock"
          "SHELL=${lib.getExe t3Setup.shell}"
          "PATH=${homeDirectory}/.local/bin:/run/wrappers/bin:/etc/profiles/per-user/${userName}/bin:/run/current-system/sw/bin"
        ];
        WorkingDirectory = homeDirectory;
        Restart = "on-failure";
        RestartSec = 5;
        # Cap shutdown so losing Tailscale/NetworkManager mid-poweroff cannot
        # stall logout/reboot for t3's 10s managed-tunnel release timeout.
        TimeoutStopSec = "4s";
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
