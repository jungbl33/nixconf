{
  config,
  lib,
  pkgs,
  ...
}:
let
  stateDir = "/var/lib/vega-morning-build";
  builderAtticConfig = "${stateDir}/xdg/attic/config.toml";
  vegaMorningBuild = pkgs.writeShellApplication {
    name = "vega-morning-build";
    runtimeInputs = [
      pkgs.attic-client
      pkgs.coreutils
      pkgs.git
      pkgs.openssh
      pkgs.python3
    ];
    text = ''
      exec python3 ${./morning-build.py} "$@"
    '';
  };
  hostSetupMorningBuilder = pkgs.writeShellApplication {
    name = "host-setup-morning-builder";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
      pkgs.systemd
    ];
    text = builtins.readFile ./host-setup-morning-builder.sh;
  };
in
{
  systemd.tmpfiles.rules = [
    "d ${stateDir} 0755 root root -"
    "d ${stateDir}/home 0700 root root -"
    "d ${stateDir}/home/.ssh 0700 root root -"
    "d ${stateDir}/xdg 0700 root root -"
  ];

  # Run at 04:30 Asia/Seoul (30 minutes after Orion's 04:00 daily flake update)
  # so every host's prebuilt signed closure is cached on Vega before morning work.
  systemd.services.vega-morning-build = {
    description = "Morning all-host NixOS build with grimoire offload and Vega Attic cache push";
    after = [
      "network-online.target"
      "tailscaled.service"
      "atticd.service"
    ];
    wants = [
      "network-online.target"
      "atticd.service"
    ];
    path = [
      config.nix.package
      pkgs.attic-client
      pkgs.coreutils
      pkgs.git
      pkgs.openssh
      pkgs.python3
    ];
    unitConfig = {
      ConditionPathExists = builderAtticConfig;
      RequiresMountsFor = [ "/srv" ];
    };
    serviceConfig = {
      Type = "oneshot";
      Environment = [
        "XDG_CONFIG_HOME=${stateDir}/xdg"
        "HOME=${stateDir}/home"
      ];
      ExecStart = lib.getExe vegaMorningBuild;
      TimeoutStartSec = "3h";
      Nice = 10;
      IOSchedulingClass = "idle";
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectHome = true;
      RestrictSUIDSGID = true;
    };
  };

  systemd.timers.vega-morning-build = {
    description = "Daily 04:30 Asia/Seoul NixOS all-host build and Attic cache warm-up";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 04:30:00";
      Persistent = false;
    };
  };

  environment.systemPackages = [
    vegaMorningBuild
    hostSetupMorningBuilder
  ];
}
