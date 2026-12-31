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

  t3WorkstationPrepare = t3Setup.mkPrepareRuntimeScript {
    name = "t3-workstation-prepare-runtime";
    inherit
      codexPackage
      antigravityPackage
      claudeCodePackage
      ;
    desktopSettingsOverlay = {
      localEnvironmentEnabled = false;
    };
  };
in
{
  # Keep the workstation user manager running across lock/logout/boot so peer
  # T3 environment links over Tailscale HTTPS remain reachable continuously.
  users.users.${userName}.linger = true;

  services.caddy.virtualHosts = t3Setup.caddyVirtualHosts;

  # Caddy proxies t3.<host>.tailscale.jungbl33.com to 127.0.0.1:3773; never open
  # the loopback T3 port directly in any firewall scope.
  assertions = [
    (t3Setup.mkClosedPortAssertion config "Workstation T3 loopback port must remain closed; Caddy proxies it over Tailscale HTTPS.")
  ];

  systemd.user.tmpfiles.users.${userName}.rules = [
    "d ${t3State} 0700 - - -"
  ];

  hjem.users.${userName} = {
    packages = [
      t3CodePackage
    ]
    ++ t3Setup.packages;

    environment.sessionVariables = t3Setup.sessionVariables;

    systemd.services.t3code = {
      description = "T3 Code loopback backend on workstation";
      unitConfig = {
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      wantedBy = [ "default.target" ];

      serviceConfig = {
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
    };
  };
}
