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
  r2RepoFile = "${secretsDir}/r2-repository";
  r2PasswordFile = "${secretsDir}/r2-password";
  r2EnvFile = "${secretsDir}/r2-env";
  workstationMaintenanceSchedules = {
    torvalds = "Sun *-*-* 05:45:00";
    turing = "Sun *-*-* 05:55:00";
    neumann = "Sun *-*-* 06:05:00";
  };
  mkWorkstationMaintenanceBackup = hostName: onCalendar: {
    repository = "/srv/restic/${hostName}";
    passwordFile = "${secretsDir}/${hostName}-password";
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
      OnCalendar = onCalendar;
      Persistent = true;
    };
  };
  mkWorkstationMaintenanceUnit = hostName: {
    unitConfig = {
      ConditionPathExists = [
        "${secretsDir}/${hostName}-password"
        "/srv/restic/${hostName}/config"
      ];
      RequiresMountsFor = [ "/srv" ];
    };
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };
  hostSetupResticServer = pkgs.writeShellApplication {
    name = "host-setup-restic-server";
    runtimeInputs = [
      pkgs.apacheHttpd
      pkgs.coreutils
      pkgs.curl
      pkgs.openssl
      pkgs.restic
      pkgs.systemd
      pkgs.util-linux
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

  # Because client HTTP access is strictly append-only, Vega owns retention
  # pruning and periodic integrity verification locally as the `restic` user
  # so repacked files keep matching ownership for restic-rest-server.
  services.restic.backups = {
    orion-maintenance = {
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
  }
  // lib.mapAttrs' (
    hostName: onCalendar:
    lib.nameValuePair "${hostName}-maintenance" (mkWorkstationMaintenanceBackup hostName onCalendar)
  ) workstationMaintenanceSchedules;

  systemd.services = {
    restic-rest-server.unitConfig = {
      ConditionPathExists = htpasswdFile;
      RequiresMountsFor = [ "/srv" ];
    };

    restic-backups-orion-maintenance = {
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

    # Weekly non-destructive off-site copy of Orion's latest snapshot from Vega
    # to Cloudflare R2. Using `restic copy latest` (rather than rclone sync or
    # automated prune) keeps R2 isolated from accidental local deletions on Vega
    # and avoids uploading seven daily SQLite snapshots per week so storage stays
    # inside R2's 10 GB free tier. Note: unlike Orion->Vega's --append-only REST
    # endpoint, this is NOT server-enforced against a root compromise of Vega
    # because R2's Object Read & Write token permits DeleteObject unless
    # Cloudflare R2 Bucket Lock rules (excluding `locks/`) are configured on the
    # bucket. Stays inert via ConditionPathExists until configured with
    # `host-setup-restic-server --setup-r2`.
    restic-copy-orion-to-r2 = {
      description = "Copy latest Orion restic snapshot from Vega to Cloudflare R2";
      after = [
        "network-online.target"
        "restic-backups-orion-maintenance.service"
      ];
      wants = [ "network-online.target" ];
      unitConfig = {
        ConditionPathExists = [
          orionPasswordFile
          "/srv/restic/orion/config"
          r2RepoFile
          r2PasswordFile
          r2EnvFile
        ];
        RequiresMountsFor = [ "/srv" ];
      };
      serviceConfig = {
        Type = "oneshot";
        User = "restic";
        Group = "restic";
        EnvironmentFile = r2EnvFile;
        CacheDirectory = "restic-copy-orion-to-r2";
        CacheDirectoryMode = "0700";
        Environment = [ "RESTIC_CACHE_DIR=/var/cache/restic-copy-orion-to-r2" ];
        Nice = 10;
        IOSchedulingClass = "idle";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe pkgs.restic)
          "--retry-lock"
          "30m"
          "--from-repo"
          "/srv/restic/orion"
          "--from-password-file"
          orionPasswordFile
          "--repository-file"
          r2RepoFile
          "--password-file"
          r2PasswordFile
          "copy"
          "latest"
        ];
      };
    };
  }
  // lib.mapAttrs' (
    hostName: _:
    lib.nameValuePair "restic-backups-${hostName}-maintenance" (mkWorkstationMaintenanceUnit hostName)
  ) workstationMaintenanceSchedules;

  systemd.timers.restic-copy-orion-to-r2 = {
    description = "Weekly copy of latest Orion restic snapshot to Cloudflare R2";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "Sun *-*-* 06:30:00";
      Persistent = true;
    };
  };

  # Keep WAN port 8000 closed; accept connections only via Tailscale and lo.
  networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts = [ resticPort ];

  environment.systemPackages = [
    hostSetupResticServer
  ];
}
