{
  t3CodePackage,
  t3NodePackage,
}:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  userName = "jungblee";
  userGroup = "users";
  homeDirectory = "/home/${userName}";
  t3State = "${homeDirectory}/.local/state/t3code/orion";
  t3Server = "${t3CodePackage}/libexec/t3code/apps/server/dist/bin.mjs";
  t3Host = "127.0.0.1";
  t3Port = 39773;
  launchRuntimeDirectory = "t3code-tailnet-launch";
  launchSocket = "/run/${launchRuntimeDirectory}/launch.sock";
  onboardingStateDirectory = "/var/lib/t3code-tailnet-ingress";
  onboardingMarker = "${onboardingStateDirectory}/onboarded-v1";
  httpsPort = 443;
  tailscale = lib.getExe config.services.tailscale.package;
  brokerSource = pkgs.writeText "t3-tailnet-launch.py" (builtins.readFile ./t3-tailnet-launch.py);

  rootServeArguments = [
    "serve"
    "--bg"
    "--yes"
    "--https=${toString httpsPort}"
    "--set-path=/"
    "http://${t3Host}:${toString t3Port}"
  ];
  launchServeArguments = [
    "serve"
    "--bg"
    "--yes"
    "--https=${toString httpsPort}"
    "--set-path=/launch"
    "unix:${launchSocket}"
  ];
  rootServeOffArguments = [
    "serve"
    "--https=${toString httpsPort}"
    "--set-path=/"
    "off"
  ];
  launchServeOffArguments = [
    "serve"
    "--https=${toString httpsPort}"
    "--set-path=/launch"
    "off"
  ];

  serveStart = pkgs.writeShellApplication {
    name = "t3code-tailscale-serve-start";
    text = ''
      ${tailscale} wait --timeout=30s

      ${lib.escapeShellArgs ([ tailscale ] ++ rootServeArguments)}
      cleanup_partial() {
        ${lib.escapeShellArgs ([ tailscale ] ++ rootServeOffArguments)} >/dev/null 2>&1 || true
      }
      trap cleanup_partial EXIT

      ${lib.escapeShellArgs ([ tailscale ] ++ launchServeArguments)}
      trap - EXIT
    '';
  };

  serveStop = pkgs.writeShellApplication {
    name = "t3code-tailscale-serve-stop";
    text = ''
      # Handler absence is already the desired stopped state. Keep cleanup
      # idempotent so drift cannot prevent service stop or re-onboarding.
      ${lib.escapeShellArgs ([ tailscale ] ++ launchServeOffArguments)} || true
      ${lib.escapeShellArgs ([ tailscale ] ++ rootServeOffArguments)} || true
    '';
  };

  tailnetOnboard = pkgs.writeShellApplication {
    name = "orion-t3-tailnet-onboard";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.systemd
    ];
    text = ''
      if test "$(id -u)" -ne 0; then
        echo "orion-t3-tailnet-onboard must run as root (use sudo)." >&2
        exit 1
      fi

      serve_unit=t3code-tailscale-serve.service
      marker=${lib.escapeShellArg onboardingMarker}

      cleanup_partial() {
        ${lib.escapeShellArgs ([ tailscale ] ++ launchServeOffArguments)} >/dev/null 2>&1 || true
        ${lib.escapeShellArgs ([ tailscale ] ++ rootServeOffArguments)} >/dev/null 2>&1 || true
      }

      rm -f "$marker"
      trap cleanup_partial EXIT
      systemctl stop "$serve_unit"
      systemctl start tailscaled.service
      ${tailscale} wait --timeout=2m

      # Keep this operator-facing command interactive. Tailscale's HTTPS
      # capability flow presents the one-time certificate-transparency consent
      # independently of --yes; the persistent unit is gated on the marker
      # created only after that capability is observable.
      ${lib.escapeShellArgs (
        [ tailscale ] ++ builtins.filter (argument: argument != "--yes") rootServeArguments
      )}
      ${lib.escapeShellArgs (
        [ tailscale ] ++ builtins.filter (argument: argument != "--yes") launchServeArguments
      )}
      status_json="$(${tailscale} status --json --peers=false)"
      if ! printf '%s' "$status_json" | jq -e '
        (.Self.DNSName? // "" | rtrimstr(".")) as $self
        | ($self != "")
          and any((.CertDomains? // [])[]; rtrimstr(".") == $self)
      ' >/dev/null; then
        echo "Tailscale HTTPS consent is not established for Orion's current DNS name." >&2
        exit 1
      fi
      ${tailscale} serve status --json >/dev/null

      install -m 0600 /dev/null "$marker"
      trap - EXIT
      systemctl start "$serve_unit"
      ${tailscale} serve status
    '';
  };

  brokerCommand = lib.escapeShellArgs [
    (lib.getExe pkgs.python3)
    "-I"
    "-B"
    (toString brokerSource)
    "--listen-socket"
    launchSocket
    "--t3-port"
    (toString t3Port)
    "--tailscale"
    tailscale
    "--node"
    (lib.getExe t3NodePackage)
    "--t3-server"
    t3Server
    "--base-dir"
    t3State
    "--home"
    homeDirectory
    "--expected-node-name"
    config.networking.hostName
  ];

  portInScope =
    port: scope:
    builtins.elem port (scope.allowedTCPPorts or [ ])
    || builtins.any (range: range.from <= port && port <= range.to) (scope.allowedTCPPortRanges or [ ]);
  firewallScopes = [
    config.networking.firewall
  ]
  ++ builtins.attrValues config.networking.firewall.interfaces;
  tcpPortOpen = port: builtins.any (portInScope port) firewallScopes;
in
{
  environment.systemPackages = [ tailnetOnboard ];

  # The user-level T3 capsule declares the same directory. This matching
  # system rule closes the boot race before the system-level broker constructs
  # its private mount namespace.
  systemd.tmpfiles.rules = [
    "d ${t3State} 0700 ${userName} ${userGroup} -"
    "d ${onboardingStateDirectory} 0700 root root -"
  ];

  systemd.services = {
    t3code-tailnet-launch = {
      description = "T3 Code owner-only tailnet launch broker";
      after = [
        "systemd-tmpfiles-setup.service"
        "tailscaled.service"
      ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      environment = {
        HOME = homeDirectory;
        T3CODE_HOME = t3State;
      };
      unitConfig = {
        StartLimitIntervalSec = 300;
        StartLimitBurst = 10;
      };
      serviceConfig = {
        Type = "simple";
        User = userName;
        Group = userGroup;
        ExecStart = brokerCommand;
        WorkingDirectory = t3State;
        Restart = "always";
        RestartSec = "5s";
        TimeoutStopSec = "15s";
        KillMode = "control-group";
        UMask = "0077";

        AmbientCapabilities = "";
        CapabilityBoundingSet = "";
        IPAddressAllow = [ "127.0.0.0/8" ];
        IPAddressDeny = "any";
        LimitNOFILE = 128;
        LockPersonality = true;
        MemoryMax = "512M";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = "read-only";
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ t3State ];
        RuntimeDirectory = launchRuntimeDirectory;
        RuntimeDirectoryMode = "0700";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        TasksMax = 64;
      };
    };

    t3code-tailscale-serve = {
      description = "Private Tailscale Serve ingress for T3 Code";
      after = [
        "tailscaled.service"
        "t3code-tailnet-launch.service"
      ];
      requires = [ "tailscaled.service" ];
      wants = [ "t3code-tailnet-launch.service" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig = {
        ConditionPathExists = onboardingMarker;
        StartLimitIntervalSec = 0;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe serveStart;
        ExecStop = lib.getExe serveStop;
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = "15s";
        TimeoutStartSec = "1min";
        TimeoutStopSec = "30s";
        UMask = "0077";

        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
      };
    };
  };

  assertions = [
    {
      assertion = config.networking.hostName == "orion";
      message = "The T3 tailnet ingress is an Orion-only network result.";
    }
    {
      assertion = config.services.tailscale.enable;
      message = "The Orion T3 tailnet ingress requires the fleet Tailscale client.";
    }
    {
      assertion = !config.services.tailscale.serve.enable;
      message = "The Orion T3 handlers use node-scoped Serve; Tailscale Services must not also own Serve state.";
    }
    {
      assertion = config.users.users.${userName}.isNormalUser;
      message = "The T3 tailnet launch broker requires Jungblee's normal user capsule.";
    }
    {
      assertion = builtins.all (port: !tcpPortOpen port) [
        httpsPort
        t3Port
      ];
      message = "Orion TCP 443 and 39773 must remain closed in the NixOS firewall; Tailscale Serve owns private ingress.";
    }
  ];
}
