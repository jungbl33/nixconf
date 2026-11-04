{
  config,
  lib,
  pkgs,
  ...
}:
let
  tailscaleInterface = config.services.tailscale.interfaceName;
  atticPort = 8080;
  atticEnvFile = "/var/lib/atticd-secrets/atticd.env";
  hostSetupAttic = pkgs.writeShellApplication {
    name = "host-setup-attic";
    runtimeInputs = [
      pkgs.attic-client
      pkgs.coreutils
      pkgs.curl
      pkgs.gnused
      pkgs.openssl
      pkgs.systemd
    ];
    text = builtins.readFile ./host-setup-attic.sh;
  };
in
{
  # Use a static system account instead of DynamicUser so atticd and
  # atticd-atticadm share deterministic ownership of both /var/lib/atticd
  # (SQLite DB) and /srv/attic/storage (2 TB data disk).
  users.groups.atticd = { };
  users.users.atticd = {
    isSystemUser = true;
    group = "atticd";
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/atticd-secrets 0700 root root -"
    "d /srv/attic 0750 atticd atticd -"
    "d /srv/attic/storage 0750 atticd atticd -"
  ];

  services.atticd = {
    enable = true;
    environmentFile = atticEnvFile;
    settings = {
      listen = "[::]:${toString atticPort}";
      allowed-hosts = [
        "127.0.0.1:${toString atticPort}"
        "localhost:${toString atticPort}"
        "vega:${toString atticPort}"
        "vega.tail40b338.ts.net:${toString atticPort}"
        "100.85.69.43:${toString atticPort}"
      ];
      api-endpoint = "http://vega:${toString atticPort}/";
      database.url = "sqlite:///var/lib/atticd/server.db?mode=rwc";
      storage = {
        type = "local";
        path = "/srv/attic/storage";
      };
      # /srv sits on a 2 TB rotational storage disk (high capacity, low random
      # IOPS). Disabling 64 KiB micro-chunking avoids tens of thousands of tiny
      # chunk files per closure (~5% dedup) while keeping whole-NAR zstd fast.
      chunking = {
        nar-size-threshold = 0;
        min-size = 16384;
        avg-size = 65536;
        max-size = 262144;
      };
      compression = {
        type = "zstd";
        level = 3;
      };
      garbage-collection = {
        interval = "12 hours";
        default-retention-period = "3 months";
      };
    };
  };

  # Skip starting cleanly until host-setup-attic generates the RS256 secret,
  # and wait for the 2 TB /srv mount before serving local chunk storage.
  systemd.services.atticd = {
    unitConfig = {
      ConditionPathExists = atticEnvFile;
      RequiresMountsFor = [ "/srv" ];
    };
    serviceConfig.DynamicUser = lib.mkForce false;
  };

  # Expose Attic strictly on Tailscale (WireGuard-encrypted tailnet) and lo,
  # keeping WAN port 8080 closed.
  networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts = [ atticPort ];

  environment.systemPackages = [
    hostSetupAttic
  ];
}
