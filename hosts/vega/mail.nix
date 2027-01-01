{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vega.mail;
  tailscaleInterface = config.services.tailscale.interfaceName;
  bulwarkPkg = pkgs.callPackage ./bulwark-pkg.nix { };
  stalwartPkg = pkgs.stalwart_1;
  tailscale = lib.getExe pkgs.tailscale;

  secretsDir = "/var/lib/vega-mail-secrets";
  healthDir = "/var/lib/vega-health";
  stalwartAdminPwFile = "${secretsDir}/stalwart-admin-password";
  bulwarkSessionSecretFile = "${secretsDir}/bulwark-session-secret";
  mailResticPwFile = "${secretsDir}/mail-restic-password";
  r2SecretsDir = "/var/lib/vega-restic-secrets";
  r2MailRepoFile = "${r2SecretsDir}/r2-mail-repository";
  r2MailPwFile = "${r2SecretsDir}/r2-mail-password";
  r2EnvFile = "${r2SecretsDir}/r2-env";

  stalwartDbDir = "/var/lib/stalwart/db";
  stalwartBlobDir = "/srv/stalwart/blobs";
  stalwartHttpPort = 8081; # Avoids atticd (8080) and restic-rest-server (8000).
  bulwarkPort = 3000;
  mailHealthPort = 9108; # Tailscale-only read-only health JSON (never exposed on WAN).
  stalwartPublicUrl =
    if cfg.openPublicMailPorts then
      "https://${cfg.mailDomain}"
    else
      "https://vega.tail40b338.ts.net:${toString stalwartHttpPort}";

  # Keep RocksDB metadata on NVMe (/) while host-setup-mail --init points
  # Stalwart's FileSystem BlobStore at the 2 TB HDD (/srv/stalwart/blobs).
  stalwartConfigFile = (pkgs.formats.json { }).generate "stalwart.json" {
    "@type" = "RocksDb";
    path = stalwartDbDir;
  };

  stalwartBackupMarker = "/run/vega-mail-backup-stopped-stalwart";
  systemctlBin = "${pkgs.systemd}/bin/systemctl";

  vegaMailHealth = pkgs.writeShellApplication {
    name = "vega-mail-health";
    runtimeInputs = [
      pkgs.python3
      pkgs.systemd
    ];
    text = ''
      exec python3 ${./mail-health.py} "$@"
    '';
  };

  drillWorkDir = "/srv/vega-mail-r2-drill";
  vegaMailRestoreDrill = pkgs.writeShellApplication {
    name = "vega-mail-restore-drill";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.python3
      pkgs.restic
      pkgs.util-linux
      stalwartPkg
    ];
    text = ''
      exec python3 ${./mail-restore-drill.py} "$@"
    '';
  };

  hostSetupMail = pkgs.writeShellApplication {
    name = "host-setup-mail";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gnugrep
      pkgs.openssl
      pkgs.python3
      pkgs.restic
      pkgs.stalwart-cli
      pkgs.systemd
      pkgs.util-linux
      stalwartPkg
    ];
    runtimeEnv = {
      MAIL_DOMAIN = cfg.mailDomain;
      WEBMAIL_DOMAIN = cfg.webmailDomain;
      OPEN_PUBLIC_MAIL_PORTS = lib.boolToString cfg.openPublicMailPorts;
      EXPOSE_BULWARK_PUBLICLY = lib.boolToString cfg.exposeBulwarkPublicly;
      STALWART_PUBLIC_URL = stalwartPublicUrl;
      STALWART_CONFIG_FILE = stalwartConfigFile;
      STALWART_DB_DIR = stalwartDbDir;
      STALWART_BLOB_DIR = stalwartBlobDir;
    };
    text = builtins.readFile ./host-setup-mail.sh;
  };
in
{
  # Explicit operator choices for Vega's Phase 3 mail stack (matching the
  # 2026-12-10 architecture: inbound SMTP :25, outbound SMTP2GO relay 587/465,
  # NVMe metadata DB + 2 TB HDD blobs, Caddy :443 + Bulwark Full Edition).
  # All public ports stay closed and jungbl33.com MX stays untouched until
  # inbound port 25 and test-subdomain end-to-end delivery succeed.
  options.vega.mail = {
    mailDomain = lib.mkOption {
      type = lib.types.str;
      default = "mx.jungbl33.com";
      description = "Public mail/JMAP hostname for Stalwart (MX target, JMAP, and Admin UI).";
    };
    webmailDomain = lib.mkOption {
      type = lib.types.str;
      default = "mail.jungbl33.com";
      description = "Public Bulwark HTTPS hostname when exposeBulwarkPublicly is enabled.";
    };
    openPublicMailPorts = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open WAN TCP 25/80/443/465/993 and enable public Caddy ingress for mailDomain.";
    };
    exposeBulwarkPublicly = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Expose Bulwark on public HTTPS (webmailDomain); when false, Bulwark stays Tailscale-only.";
    };
  };

  config = {
    assertions = [
      {
        assertion = !cfg.exposeBulwarkPublicly || cfg.openPublicMailPorts;
        message = "vega.mail.exposeBulwarkPublicly requires vega.mail.openPublicMailPorts (for Caddy HTTPS on 80/443).";
      }
    ];

    users.groups.stalwart = { };
    users.groups.stalwart-drill = { };
    users.groups.mail-certs = lib.mkIf cfg.openPublicMailPorts { };
    users.users.stalwart = {
      isSystemUser = true;
      group = "stalwart";
      extraGroups = lib.optionals cfg.openPublicMailPorts [ "mail-certs" ];
    };
    # Dedicated unprivileged UID/GID for the isolated R2 restore drill so the
    # restored server never shares UID, groups, or mail-certs access with live stalwart.
    users.users.stalwart-drill = {
      isSystemUser = true;
      group = "stalwart-drill";
    };
    users.users.caddy = lib.mkIf cfg.openPublicMailPorts {
      extraGroups = [ "mail-certs" ];
    };

    # Issue a single Let's Encrypt certificate for mailDomain shared by Caddy
    # (:443 JMAP) and Stalwart (:25 STARTTLS, :465, :993) via HTTP-01 webroot.
    # Keep webroot outside /var/lib/acme so NixOS's 10-acme tmpfiles owns it
    # at 0755 without colliding with /var/lib/acme's 0750 state directories.
    security.acme = lib.mkIf cfg.openPublicMailPorts {
      acceptTerms = true;
      defaults.email = "postmaster@jungbl33.com";
      certs.${cfg.mailDomain} = {
        webroot = "/var/lib/acme-challenge";
        group = "mail-certs";
        reloadServices = [ "caddy.service" ];
        postRun = "${systemctlBin} try-restart stalwart.service";
      };
    };

    systemd.services."acme-order-renew-${cfg.mailDomain}" = lib.mkIf cfg.openPublicMailPorts {
      after = [ "caddy.service" ];
      wants = [ "caddy.service" ];
    };

    systemd.tmpfiles.rules = [
      "d ${secretsDir} 0750 root root -"
      "d ${healthDir} 0755 root root -"
      "d /var/lib/stalwart 0750 stalwart stalwart -"
      "d ${stalwartDbDir} 0750 stalwart stalwart -"
      "d /srv/stalwart 0750 stalwart stalwart -"
      "d ${stalwartBlobDir} 0750 stalwart stalwart -"
      "d /srv/restic/vega-mail 0750 root root -"
      "d ${drillWorkDir} 0750 root root -"
      "R! ${drillWorkDir}/restore - - - -"
      "r! ${drillWorkDir}/stalwart.json - - - -"
      "r! ${drillWorkDir}/snapshot.json - - - -"
    ];

    # Stalwart 1.x (stalwart_1) uses a minimal JSON DataStore pointer:
    # RocksDB metadata on NVMe (/var/lib/stalwart/db) plus FileSystem BlobStore
    # on the 2 TB HDD (/srv/stalwart/blobs). nixpkgs's built-in services.stalwart
    # module still targets 0.15 TOML.
    systemd.services.stalwart = {
      description = "Stalwart Mail and Collaboration Server (1.x)";
      wantedBy = [ "multi-user.target" ];
      after = [
        "local-fs.target"
        "network-online.target"
      ]
      ++ lib.optionals cfg.openPublicMailPorts [ "acme-${cfg.mailDomain}.service" ];
      wants = [
        "network-online.target"
      ]
      ++ lib.optionals cfg.openPublicMailPorts [ "acme-${cfg.mailDomain}.service" ];
      unitConfig = {
        ConditionPathExists = [
          stalwartConfigFile
          stalwartAdminPwFile
        ];
        RequiresMountsFor = [ "/srv" ];
      };
      script = ''
        STALWART_RECOVERY_ADMIN="admin:$(${pkgs.systemd}/bin/systemd-creds cat admin)" \
          exec ${lib.getExe stalwartPkg} --config=${stalwartConfigFile}
      '';
      serviceConfig = {
        Type = "simple";
        LimitNOFILE = 65536;
        KillMode = "process";
        KillSignal = "SIGINT";
        Restart = "on-failure";
        RestartSec = 5;
        SyslogIdentifier = "stalwart";

        LoadCredential = [ "admin:${stalwartAdminPwFile}" ];
        Environment = [ "STALWART_PUBLIC_URL=${stalwartPublicUrl}" ];

        User = "stalwart";
        Group = "stalwart";
        SupplementaryGroups = lib.optionals cfg.openPublicMailPorts [ "mail-certs" ];
        ReadOnlyPaths = lib.optionals cfg.openPublicMailPorts [ "/var/lib/acme/${cfg.mailDomain}" ];
        ReadWritePaths = [ "/srv/stalwart" ];
        CacheDirectory = "stalwart";
        StateDirectory = "stalwart";
        StateDirectoryMode = "0750";

        AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
        CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];

        DeviceAllow = [ "" ];
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateUsers = false; # Required for CAP_NET_BIND_SERVICE (25/465/993).
        ProcSubset = "pid";
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
        ];
        UMask = "0077";
      };
    };

    # Serve Stalwart's HTTP/Admin interface over Tailscale HTTPS (:8081) only
    # when public HTTPS ingress is closed, because Stalwart 1.3 OAuth2 requires
    # the browser origin to match STALWART_PUBLIC_URL.
    systemd.services.stalwart-admin-tailscale-serve = lib.mkIf (!cfg.openPublicMailPorts) {
      description = "Tailscale Serve for Stalwart HTTP/Admin UI";
      after = [
        "tailscaled.service"
        "stalwart.service"
      ];
      requires = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = stalwartAdminPwFile;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStartPre = "${tailscale} wait";
        ExecStart = "${tailscale} serve --bg --https=${toString stalwartHttpPort} http://127.0.0.1:${toString stalwartHttpPort}";
        ExecStop = "${tailscale} serve --https=${toString stalwartHttpPort} off";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    # Bulwark 1.26.1 stays bound strictly to loopback; ingress is either
    # Tailscale Serve HTTPS (:3000, default) or public Caddy HTTPS.
    services.bulwark = {
      enable = true;
      package = bulwarkPkg;
      hostname = "127.0.0.1";
      port = bulwarkPort;
      updateCheck.enabled = false;
      telemetry.enabled = false;
      settings = {
        jmapServerUrl = stalwartPublicUrl;
        stalwartFeaturesEnabled = true;
        settingsSyncEnabled = true;
        sessionSecretFile = bulwarkSessionSecretFile;
      };
    };

    systemd.services.bulwark = {
      unitConfig.ConditionPathExists = bulwarkSessionSecretFile;
      environment.PLUGIN_SECRETS_DIR = "/var/lib/bulwark/plugin-secrets";
      serviceConfig = {
        DynamicUser = lib.mkForce false;
        AmbientCapabilities = lib.mkForce [ ];
        CapabilityBoundingSet = lib.mkForce [ ];
      };
    };

    systemd.services.bulwark-tailscale-serve = lib.mkIf (!cfg.exposeBulwarkPublicly) {
      description = "Tailscale Serve for Bulwark webmail";
      after = [
        "tailscaled.service"
        "bulwark.service"
      ]
      ++ lib.optionals (!cfg.openPublicMailPorts) [ "stalwart-admin-tailscale-serve.service" ];
      requires = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = bulwarkSessionSecretFile;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStartPre = "${tailscale} wait";
        ExecStart = "${tailscale} serve --bg --https=${toString bulwarkPort} http://127.0.0.1:${toString bulwarkPort}";
        ExecStop = "${tailscale} serve --https=${toString bulwarkPort} off";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    # Public HTTPS ingress (only when openPublicMailPorts is approved).
    # mailDomain serves HTTP-01 ACME challenges for the shared mail-certs TLS
    # certificate used by both Caddy (:443) and Stalwart (:25/:465/:993), and
    # proxies HTTPS (JMAP, CalDAV/CardDAV, OAuth2, Web Admin) to Stalwart.
    services.caddy = lib.mkIf cfg.openPublicMailPorts {
      enable = true;
      openFirewall = false;
      virtualHosts = {
        "http://${cfg.mailDomain}".extraConfig = ''
          handle /.well-known/acme-challenge/* {
            root * /var/lib/acme-challenge
            file_server
          }
          handle {
            redir https://{host}{uri} 308
          }
        '';
        "https://${cfg.mailDomain}".extraConfig = ''
          tls /var/lib/acme/${cfg.mailDomain}/fullchain.pem /var/lib/acme/${cfg.mailDomain}/key.pem
          reverse_proxy http://127.0.0.1:${toString stalwartHttpPort}
        '';
        # Read-only operational health JSON (backup/R2/ACME/disk state, zero
        # secrets) served strictly over Tailscale via tailscale0 firewall rule.
        "http://:${toString mailHealthPort}".extraConfig = ''
          handle /health.json {
            root * ${healthDir}
            file_server
          }
          handle {
            respond 404
          }
        '';
      }
      // lib.optionalAttrs cfg.exposeBulwarkPublicly {
        ${cfg.webmailDomain}.extraConfig = ''
          reverse_proxy http://127.0.0.1:${toString bulwarkPort}
        '';
      };
    };

    systemd.services.caddy = lib.mkIf cfg.openPublicMailPorts {
      after = [ "acme-${cfg.mailDomain}.service" ];
      wants = [ "acme-${cfg.mailDomain}.service" ];
      serviceConfig.SupplementaryGroups = [ "mail-certs" ];
    };

    networking.firewall.allowedTCPPorts = lib.mkIf cfg.openPublicMailPorts [
      25
      80
      443
      465
      993
    ];
    networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts =
      lib.mkIf cfg.openPublicMailPorts
        [
          mailHealthPort
        ];

    # Keep only the snapshot here. Stalwart must stay stopped while Restic
    # reads RocksDB and the blob store, and cleanup runs only in ExecStopPost.
    services.restic.backups.vega-mail = {
      repository = "/srv/restic/vega-mail";
      passwordFile = mailResticPwFile;
      paths = [
        stalwartDbDir
        stalwartBlobDir
        "/var/lib/bulwark"
      ];
      extraBackupArgs = [
        "--one-file-system"
        "--tag=vega"
        "--tag=mail"
        "--tag=daily"
      ];
      timerConfig = {
        OnCalendar = "*-*-* 03:45:00";
        Persistent = true;
      };
      backupPrepareCommand = ''
        rm -f ${stalwartBackupMarker}
        # After= orders queued jobs. If maintenance is already running, wait
        # here while mail is online. A running oneshot is still "activating".
        while true; do
          state=$(${systemctlBin} show -P ActiveState restic-backups-vega-mail-maintenance.service) || exit 1
          case "$state" in
            inactive|failed) break ;;
            activating|active|deactivating) sleep 5 ;;
            *) exit 1 ;;
          esac
        done
        ${lib.getExe pkgs.restic} --repo /srv/restic/vega-mail --password-file ${mailResticPwFile} unlock || exit 1
        if ${systemctlBin} is-active --quiet stalwart.service; then
          touch ${stalwartBackupMarker}
          ${systemctlBin} stop stalwart.service
        fi
      '';
      backupCleanupCommand = ''
        if [ -f ${stalwartBackupMarker} ]; then
          rm -f ${stalwartBackupMarker}
          ${systemctlBin} start stalwart.service
        fi
      '';
    };

    systemd.services.restic-backups-vega-mail = {
      unitConfig = {
        ConditionPathExists = [
          mailResticPwFile
          "/srv/restic/vega-mail/config"
        ];
        RequiresMountsFor = [ "/srv" ];
      };
      serviceConfig = {
        Nice = 10;
        IOSchedulingClass = "idle";
        ExecStartPost = "${lib.getExe vegaMailHealth} --mark-success mail-backup";
      };
    };

    # Daily off-site copy of Vega's mail backup to Cloudflare R2 (inert until
    # R2 credentials and r2-mail-repository are provisioned via --setup-r2).
    systemd.services.restic-copy-vega-mail-to-r2 = {
      description = "Copy latest Vega mail restic snapshot to Cloudflare R2";
      after = [
        "network-online.target"
        "restic-backups-vega-mail.service"
      ];
      wants = [ "network-online.target" ];
      unitConfig = {
        ConditionPathExists = [
          mailResticPwFile
          "/srv/restic/vega-mail/config"
          r2MailRepoFile
          r2MailPwFile
          r2EnvFile
        ];
        RequiresMountsFor = [ "/srv" ];
      };
      serviceConfig = {
        Type = "oneshot";
        EnvironmentFile = r2EnvFile;
        CacheDirectory = "restic-copy-vega-mail-to-r2";
        CacheDirectoryMode = "0700";
        Environment = [ "RESTIC_CACHE_DIR=/var/cache/restic-copy-vega-mail-to-r2" ];
        Nice = 10;
        IOSchedulingClass = "idle";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe pkgs.restic)
          "--retry-lock"
          "30m"
          "--from-repo"
          "/srv/restic/vega-mail"
          "--from-password-file"
          mailResticPwFile
          "--repository-file"
          r2MailRepoFile
          "--password-file"
          r2MailPwFile
          "copy"
          "latest"
        ];
        ExecStartPost = "${lib.getExe vegaMailHealth} --mark-success mail-r2-copy";
      };
    };

    systemd.timers.restic-copy-vega-mail-to-r2 = {
      description = "Daily copy of latest Vega mail restic snapshot to Cloudflare R2";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 04:00:00";
        Persistent = true;
      };
    };

    # Run retention and verification with Stalwart online. Order persistent
    # timer catch-ups after both users of the local repository.
    services.restic.backups.vega-mail-maintenance = {
      repository = "/srv/restic/vega-mail";
      passwordFile = mailResticPwFile;
      paths = [ ];
      pruneOpts = [
        "--keep-daily 14"
        "--keep-weekly 8"
        "--keep-monthly 6"
      ];
      checkOpts = [ "--read-data-subset=5%" ];
      runCheck = true;
      timerConfig = {
        OnCalendar = "*-*-* 04:15:00";
        Persistent = true;
      };
    };

    systemd.services.restic-backups-vega-mail-maintenance = {
      after = [
        "restic-backups-vega-mail.service"
        "restic-copy-vega-mail-to-r2.service"
      ];
      unitConfig = {
        ConditionPathExists = [
          mailResticPwFile
          "/srv/restic/vega-mail/config"
        ];
        RequiresMountsFor = [ "/srv" ];
      };
      serviceConfig = {
        Nice = 10;
        IOSchedulingClass = "idle";
        TimeoutStartSec = "2h";
        ExecStartPost = "${lib.getExe vegaMailHealth} --mark-success mail-maintenance";
      };
    };

    # Weekly isolated Cloudflare R2 mail restore drill on the 2 TB /srv disk
    # (never sharing Vega's 60 GB NVMe root with live RocksDB):
    # 1) `fetch` validates the Cloudflare R2 mail endpoint, enforces a restore
    #    size cap and free-space headroom, restores a pinned snapshot ID with
    #    live paths masked inaccessible, and hands ownership to `stalwart-drill`.
    # 2) `verify` runs inside PrivateNetwork=true (lo only), PrivateIPC=true,
    #    ProtectProc=invisible, neutralized /etc/resolv.conf, masked host IPC
    #    sockets (/run/systemd/resolve, /run/nscd, /run/dbus, /run/tailscale),
    #    and read-only bind-mounted restored blobs under dedicated UID
    #    `stalwart-drill`; it sanitizes routes/certs/non-HTTP listeners, reads a
    #    real RFC822 mail blob via JMAP, and requires full plaintext cleanup
    #    before recording success.
    # 3) `cleanup` runs on OnFailure of either stage, and tmpfiles `R!`/`r!`
    #    sweeps any power-loss leftovers at boot.
    systemd.services.vega-mail-r2-restore-drill-cleanup = {
      description = "Remove leftover Vega R2 mail restore drill artifacts";
      unitConfig.RequiresMountsFor = [ "/srv" ];
      serviceConfig = {
        Type = "oneshot";
        ProtectSystem = "strict";
        ReadWritePaths = [ drillWorkDir ];
        ExecStart = "${lib.getExe vegaMailRestoreDrill} cleanup --work-dir ${drillWorkDir}";
      };
    };

    systemd.services.vega-mail-r2-restore-drill-fetch = {
      description = "Restore latest Vega mail snapshot from Cloudflare R2 for isolated drill";
      after = [
        "network-online.target"
        "restic-copy-vega-mail-to-r2.service"
      ];
      wants = [ "network-online.target" ];
      onFailure = [ "vega-mail-r2-restore-drill-cleanup.service" ];
      unitConfig = {
        ConditionPathExists = [
          r2MailRepoFile
          r2MailPwFile
          r2EnvFile
        ];
        RequiresMountsFor = [ "/srv" ];
      };
      serviceConfig = {
        Type = "oneshot";
        EnvironmentFile = r2EnvFile;
        ProtectSystem = "strict";
        PrivateTmp = true;
        NoNewPrivileges = true;
        ReadWritePaths = [
          drillWorkDir
          healthDir
        ];
        InaccessiblePaths = [
          "/srv/restic"
          "/srv/stalwart"
          "/var/lib/stalwart"
          "/var/lib/bulwark"
          "/var/lib/acme"
          secretsDir
        ];
        Nice = 10;
        IOSchedulingClass = "idle";
        TimeoutStartSec = "10min";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe vegaMailRestoreDrill)
          "fetch"
          "--work-dir"
          drillWorkDir
          "--health-dir"
          healthDir
          "--repo-file"
          r2MailRepoFile
          "--password-file"
          r2MailPwFile
          "--owner"
          "stalwart-drill:stalwart-drill"
          "--masked-path"
          "/srv/restic"
          "--masked-path"
          "/srv/stalwart"
          "--masked-path"
          "/var/lib/stalwart"
          "--masked-path"
          "/var/lib/bulwark"
          "--masked-path"
          "/var/lib/acme"
          "--masked-path"
          secretsDir
        ];
      };
    };

    systemd.services.vega-mail-r2-restore-drill-verify = {
      description = "Verify R2-restored Vega mail snapshot via air-gapped JMAP read";
      requires = [ "vega-mail-r2-restore-drill-fetch.service" ];
      after = [ "vega-mail-r2-restore-drill-fetch.service" ];
      onFailure = [ "vega-mail-r2-restore-drill-cleanup.service" ];
      unitConfig = {
        ConditionPathExists = [
          r2MailRepoFile
          r2MailPwFile
          r2EnvFile
        ];
        RequiresMountsFor = [ "/srv" ];
      };
      serviceConfig = {
        Type = "oneshot";
        PrivateNetwork = true;
        PrivateIPC = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ProtectProc = "invisible";
        ProcSubset = "pid";
        TemporaryFileSystem = [ "/srv/stalwart:ro" ];
        BindReadOnlyPaths = [
          "${drillWorkDir}/restore/srv/stalwart/blobs:/srv/stalwart/blobs"
          "/dev/null:/etc/resolv.conf"
        ];
        ReadWritePaths = [
          drillWorkDir
          healthDir
        ];
        InaccessiblePaths = [
          "/srv/restic"
          "/var/lib/stalwart"
          "/var/lib/bulwark"
          "/var/lib/acme"
          secretsDir
          r2SecretsDir
          "/run/systemd/resolve"
          "/run/nscd"
          "/run/dbus"
          "/run/tailscale"
        ];
        Nice = 10;
        IOSchedulingClass = "idle";
        TimeoutStartSec = "10min";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe vegaMailRestoreDrill)
          "verify"
          "--work-dir"
          drillWorkDir
          "--health-dir"
          healthDir
          "--blobs-mount-path"
          stalwartBlobDir
          "--resolv-conf-path"
          "/etc/resolv.conf"
          "--account-email"
          "me@jungbl33.com"
          "--stalwart-user"
          "stalwart-drill"
          "--masked-path"
          "/srv/restic"
          "--masked-path"
          "/var/lib/stalwart"
          "--masked-path"
          "/var/lib/bulwark"
          "--masked-path"
          "/var/lib/acme"
          "--masked-path"
          secretsDir
          "--masked-path"
          r2SecretsDir
          "--masked-path"
          "/run/systemd/resolve"
          "--masked-path"
          "/run/nscd"
          "--masked-path"
          "/run/dbus"
          "--masked-path"
          "/run/tailscale"
        ];
        ExecStartPost = "${lib.getExe vegaMailHealth} --mark-success mail-r2-restore-drill";
        ExecStopPost = "${lib.getExe vegaMailRestoreDrill} cleanup --work-dir ${drillWorkDir}";
      };
    };

    systemd.timers.vega-mail-r2-restore-drill = {
      description = "Weekly isolated Cloudflare R2 mail restore drill";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "Sun *-*-* 04:30:00";
        Persistent = true;
        Unit = "vega-mail-r2-restore-drill-verify.service";
      };
    };

    # Periodically snapshot non-sensitive unit, backup, R2, ACME, and disk
    # status into /var/lib/vega-health/health.json so Orion can monitor mail
    # backup/R2 failures over Tailscale without SSH keys or extra secrets.
    systemd.services.vega-mail-health = {
      description = "Collect read-only Vega mail backup, R2 copy, ACME, and disk health status";
      after = [ "local-fs.target" ];
      unitConfig.RequiresMountsFor = [ "/srv" ];
      serviceConfig = {
        Type = "oneshot";
        Nice = 10;
        ExecStart = "${lib.getExe vegaMailHealth} --mail-domain ${cfg.mailDomain} --acme-renew-unit ${
          config.systemd.timers."acme-renew-${cfg.mailDomain}".timerConfig.Unit
        }";
      };
    };

    systemd.timers.vega-mail-health = {
      description = "Refresh Vega mail health JSON on boot and every 15 minutes";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnCalendar = "*:0/15";
        Persistent = false;
      };
    };

    environment.systemPackages = [
      stalwartPkg
      pkgs.stalwart-cli
      pkgs.stalwart-vandelay
      hostSetupMail
      vegaMailHealth
      vegaMailRestoreDrill
    ];
  };
}
