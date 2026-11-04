{
  config,
  lib,
  pkgs,
  ...
}:
let
  tailscaleInterface = config.services.tailscale.interfaceName;
  resticPort = 8000;
  secretsDir = "/var/lib/vega-restic-secrets";
  htpasswdFile = "${secretsDir}/htpasswd";
  orionPasswordFile = "${secretsDir}/orion-password";
  hostSetupResticServer = pkgs.writeShellApplication {
    name = "host-setup-restic-server";
    runtimeInputs = [
      pkgs.apacheHttpd
      pkgs.coreutils
      pkgs.curl
      pkgs.openssl
      pkgs.systemd
    ];
    text = builtins.readFile ./host-setup-restic-server.sh;
  };
in
{
  systemd.tmpfiles.rules = [
    "d ${secretsDir} 0750 root restic -"
    "d /srv/restic 0750 restic restic -"
  ];

  # Expose an append-only, per-user Restic REST endpoint strictly over
  # Tailscale so a compromised client (Orion) can append encrypted snapshots
  # without ever deleting or overwriting historical backups.
  services.restic.server = {
    enable = true;
    dataDir = "/srv/restic";
    listenAddress = toString resticPort;
    appendOnly = true;
    privateRepos = true;
    htpasswd-file = htpasswdFile;
  };

  systemd.sockets.restic-rest-server.unitConfig = {
    ConditionPathExists = htpasswdFile;
  };

  systemd.services.restic-rest-server.unitConfig = {
    ConditionPathExists = htpasswdFile;
    RequiresMountsFor = [ "/srv" ];
  };

  # Because Orion's HTTP access is strictly append-only, Vega owns retention
  # pruning and periodic integrity verification locally as the `restic` user
  # so repacked files keep matching ownership for restic-rest-server.
  services.restic.backups.orion-maintenance = {
    repository = "/srv/restic/orion";
    passwordFile = orionPasswordFile;
    paths = [ ];
    user = "restic";
    pruneOpts = [
      "--keep-daily 14"
      "--keep-weekly 8"
      "--keep-monthly 6"
    ];
    checkOpts = [ "--read-data-subset=5%" ];
    runCheck = true;
    timerConfig = {
      OnCalendar = "Sun *-*-* 05:30:00";
      Persistent = true;
    };
  };

  systemd.services.restic-backups-orion-maintenance = {
    unitConfig = {
      ConditionPathExists = [
        orionPasswordFile
        "/srv/restic/orion/config"
      ];
      RequiresMountsFor = [ "/srv" ];
    };
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };

  # Keep WAN port 8000 closed; accept connections only via Tailscale and lo.
  networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts = [ resticPort ];

  environment.systemPackages = [
    hostSetupResticServer
  ];
}
