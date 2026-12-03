{
  lib,
  pkgs,
  t3CodePackage,
  t3State,
  listenPort,
  hostName,
  userName,
}:
let
  t3Executable = lib.getExe t3CodePackage;
  cloudflaredPath = lib.getExe pkgs.cloudflared;
  domainSuffix = "tailscale.jungbl33.com";
  fleetHosts = [
    "orion"
    "neumann"
    "torvalds"
    "turing"
  ];
  peers = builtins.filter (h: h != hostName) fleetHosts;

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
      DOMAIN_SUFFIX = domainSuffix;
      SELF_URL = "https://t3.${hostName}.${domainSuffix}";
      PEERS = lib.concatStringsSep " " peers;
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-t3-link.sh;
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
      T3CODE_CLOUDFLARED_PATH = cloudflaredPath;
      HOST_NAME = hostName;
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-t3-connect.sh;
  };
in
{
  inherit cloudflaredPath;
  packages = [
    hostSetupT3Link
    hostSetupT3Connect
  ];
  sessionVariables.T3CODE_CLOUDFLARED_PATH = cloudflaredPath;
}
