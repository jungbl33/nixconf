{
  avenPackage,
}:
{
  lib,
  pkgs,
  ...
}:
let
  aven = lib.getExe avenPackage;
  bindAddress = "127.0.0.1:3746";
  syncDomain = "orion.tailscale.jungbl33.com";
  serverDataPath = "/home/jungblee/.local/state/aven/server/sync-server.sqlite";
  clientDataPath = "/home/jungblee/.local/state/aven/db.sqlite";
  syncJoinedJqFile = ../../profiles/aven-sync-joined.jq;
  client = [
    aven
    "--db"
    clientDataPath
  ];
  clientAfter = [
    "network-online.target"
    "aven-server.service"
    "caddy.service"
  ];
  clientPreflight = pkgs.writeShellApplication {
    name = "aven-sync-preflight";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      status_json="$(${lib.escapeShellArgs client} sync status --json)" || exit 255
      state="$(jq -ersf ${lib.escapeShellArg syncJoinedJqFile} <<<"$status_json")" || exit 255
      if [[ "$state" != "ready" ]]; then
        printf 'aven-sync: Orion client sync is %s. Check "aven sync status" before starting.\n' "$state" >&2
        exit 78
      fi
    '';
  };
  hostSetupAven = pkgs.writeShellApplication {
    name = "host-setup-aven";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.systemd
    ];
    runtimeEnv = {
      AVEN_BIN = aven;
      SYNC_DOMAIN = syncDomain;
      SERVER_DATA_PATH = serverDataPath;
      CLIENT_DATA_PATH = clientDataPath;
      SYNC_JOINED_JQ_FILE = syncJoinedJqFile;
    };
    text = builtins.readFile ./host-setup-aven.sh;
  };
in
{
  # Run Aven's end-to-end encrypted sync server on loopback once operator setup
  # creates its SQLite store as jungblee.
  systemd.services = {
    aven-server = {
      description = "Aven end-to-end encrypted sync server";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig = {
        ConditionPathExists = serverDataPath;
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      serviceConfig = {
        Type = "simple";
        User = "jungblee";
        Group = "users";
        Environment = "HOME=/home/jungblee";
        ExecStart = lib.escapeShellArgs [
          aven
          "server"
          "--bind"
          bindAddress
          "--data"
          serverDataPath
        ];
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    aven-sync = {
      description = "Aven background sync for Orion clients";
      after = clientAfter;
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig = {
        ConditionPathExists = clientDataPath;
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      serviceConfig = {
        Type = "simple";
        User = "jungblee";
        Group = "users";
        Environment = "HOME=/home/jungblee";
        ExecCondition = lib.getExe clientPreflight;
        ExecStart = lib.escapeShellArgs (client ++ [ "daemon" ]);
        Restart = "on-failure";
        RestartSec = 5;
        UMask = "0077";
        NoNewPrivileges = true;
        RestrictSUIDSGID = true;
      };
    };
  };

  # Shared ACME, Caddy, and tailscale0 firewall defaults (including Orion's
  # tailscale-cloudflare-dns.age enrollment) come from profiles/tailscale-https.nix;
  # Aven overrides only the root virtual host with the loopback sync reverse proxy.
  services.caddy.virtualHosts.${syncDomain}.extraConfig = ''
    reverse_proxy http://${bindAddress}
  '';

  home-manager.users.jungblee.home.packages = [ avenPackage ];

  environment.systemPackages = [ hostSetupAven ];
}
