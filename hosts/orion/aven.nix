{
  avenPackage,
  agenixRules ? import ./aven-agenix-rules.nix,
  # Staged rollout shim: remove the `null` branch once aven-mcp-token.age and
  # aven-mcp-tunnel-token.age are enrolled in hosts/orion/.
  mcpEnrollment ? null,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  aven = lib.getExe avenPackage;
  bindAddress = "127.0.0.1:3746";
  mcpBindAddress = "127.0.0.1:3747";
  syncDomain = "orion.tailscale.jungbl33.com";
  serverDataPath = "/home/jungblee/.local/state/aven/server/sync-server.sqlite";
  clientDataPath = "/home/jungblee/.local/state/aven/db.sqlite";
  validSecret =
    rule: file:
    let
      keys = agenixRules.${rule}.publicKeys or [ ];
      isRecoveryKey =
        key: builtins.isString key && builtins.match "^age1[02-9ac-hj-np-z]{58}$" key != null;
    in
    toString file == toString (./. + "/${rule}")
    && builtins.length keys >= 2
    && builtins.isString (builtins.head keys)
    && builtins.match "ssh-ed25519 [A-Za-z0-9+/]{68}( .*)?" (builtins.head keys) != null
    && builtins.all isRecoveryKey (builtins.tail keys);
  mcpTokenSecretPath =
    if mcpEnrollment == null then
      "/run/agenix/aven-mcp-token"
    else
      config.age.secrets.aven-mcp-token.path;
  mcpTunnelSecretPath =
    if mcpEnrollment == null then
      "/run/agenix/aven-mcp-tunnel-token"
    else
      config.age.secrets.aven-mcp-tunnel-token.path;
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
      if [[ "$1" != "${if mcpEnrollment == null then "aven-sync" else "aven-mcp"}" ]]; then
        printf '%s: disabled by Orion MCP enrollment.\n' "$1" >&2
        exit 78
      fi
      status_json="$(${lib.escapeShellArgs client} sync status --json)" || exit 255
      state="$(jq -ersf ${lib.escapeShellArg syncJoinedJqFile} <<<"$status_json")" || exit 255
      if [[ "$state" != "ready" ]]; then
        printf '%s: Orion client sync is %s. Check "aven sync status" before starting.\n' "$1" "$state" >&2
        exit 78
      fi
    '';
  };
  clientService = unit: {
    Type = "simple";
    User = "jungblee";
    Group = "users";
    Environment = "HOME=/home/jungblee";
    ExecCondition = "${lib.getExe clientPreflight} ${unit}";
    Restart = "on-failure";
    RestartSec = 5;
    UMask = "0077";
    NoNewPrivileges = true;
    RestrictSUIDSGID = true;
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
      MCP_ENROLLED = if mcpEnrollment != null then "true" else "false";
      MCP_TOKEN_SECRET_PATH = mcpTokenSecretPath;
      MCP_TUNNEL_SECRET_PATH = mcpTunnelSecretPath;
      SYNC_JOINED_JQ_FILE = syncJoinedJqFile;
    };
    text = builtins.readFile ./host-setup-aven.sh;
  };
in
{
  # Optional MCP enrollment adds bearer and Cloudflare Tunnel tokens for Grok Bot.
  # Orion's Tailscale HTTPS DNS-01 credential is owned by profiles/tailscale-https.nix.
  age.secrets = lib.optionalAttrs (mcpEnrollment != null) {
    aven-mcp-token = {
      file = mcpEnrollment.tokenFile;
      owner = "root";
      group = "root";
      mode = "0400";
    };
    aven-mcp-tunnel-token = {
      file = mcpEnrollment.tunnelTokenFile;
      owner = "root";
      group = "root";
      mode = "0400";
    };
  };

  assertions = [
    {
      assertion =
        mcpEnrollment == null
        || (
          builtins.isAttrs mcpEnrollment
          &&
            builtins.attrNames mcpEnrollment == [
              "tokenFile"
              "tunnelTokenFile"
            ]
          && validSecret "aven-mcp-token.age" mcpEnrollment.tokenFile
          && validSecret "aven-mcp-tunnel-token.age" mcpEnrollment.tunnelTokenFile
          && mcpTokenSecretPath != mcpTunnelSecretPath
        );
      message = "Orion Aven MCP requires distinct token and tunnel files matching their agenix rules, each with an independent administrator age recovery recipient.";
    }
  ];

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

    # Only one process should host this client database. Order the conflict so
    # the previous worker stops before the replacement starts, and refuse manual
    # starts/restarts on the inactive mode so Conflicts= cannot stop the live
    # worker before ExecCondition runs.
    aven-sync = {
      description = "Aven background sync for Orion clients";
      after = clientAfter ++ [ "aven-mcp.service" ];
      conflicts = [ "aven-mcp.service" ];
      wants = [ "network-online.target" ];
      wantedBy = lib.optionals (mcpEnrollment == null) [ "multi-user.target" ];
      restartIfChanged = mcpEnrollment == null;
      unitConfig = {
        ConditionPathExists = clientDataPath;
        RefuseManualStart = mcpEnrollment != null;
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      serviceConfig = clientService "aven-sync" // {
        ExecStart = lib.escapeShellArgs (client ++ [ "daemon" ]);
      };
    };

    aven-mcp = {
      description = "Aven Streamable HTTP MCP server (loopback)";
      after = clientAfter;
      wants = [
        "network-online.target"
      ]
      ++ lib.optional (mcpEnrollment != null) "aven-mcp-tunnel.service";
      wantedBy = lib.optionals (mcpEnrollment != null) [ "multi-user.target" ];
      restartIfChanged = mcpEnrollment != null;
      restartTriggers = lib.optional (mcpEnrollment != null) (
        builtins.hashFile "sha256" mcpEnrollment.tokenFile
      );
      unitConfig = {
        ConditionPathExists = [
          mcpTokenSecretPath
          clientDataPath
        ];
        RefuseManualStart = mcpEnrollment == null;
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      serviceConfig = clientService "aven-mcp" // {
        EnvironmentFile = mcpTokenSecretPath;
        ExecStart = lib.escapeShellArgs (
          client
          ++ [
            "mcp"
            "--http"
            "--bind"
            mcpBindAddress
            "--sync"
          ]
        );
      };
    };

    # Publish loopback aven-mcp over an outbound Cloudflare Tunnel for cloud MCP
    # clients (such as Grok Bot) without opening any public firewall port on ens3.
    aven-mcp-tunnel = {
      description = "Cloudflare Tunnel for Orion Aven MCP";
      after = [
        "network-online.target"
        "aven-mcp.service"
      ];
      wants = [ "network-online.target" ];
      bindsTo = [ "aven-mcp.service" ];
      partOf = [ "aven-mcp.service" ];
      wantedBy = lib.optionals (mcpEnrollment != null) [ "multi-user.target" ];
      restartIfChanged = mcpEnrollment != null;
      restartTriggers = lib.optional (mcpEnrollment != null) (
        builtins.hashFile "sha256" mcpEnrollment.tunnelTokenFile
      );
      unitConfig = {
        ConditionPathExists = [
          mcpTunnelSecretPath
          mcpTokenSecretPath
          clientDataPath
        ];
        RefuseManualStart = mcpEnrollment == null;
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        EnvironmentFile = mcpTunnelSecretPath;
        ExecStart = lib.escapeShellArgs [
          (lib.getExe pkgs.cloudflared)
          "tunnel"
          "--no-autoupdate"
          "--metrics"
          "127.0.0.1:0"
          "run"
        ];
        Restart = "on-failure";
        RestartSec = 5;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        RestrictSUIDSGID = true;
      };
    };
  };

  # Shared ACME, Caddy, and tailscale0 firewall defaults come from
  # profiles/tailscale-https.nix; Aven overrides only the root virtual host
  # with the loopback sync reverse proxy.
  services.caddy.virtualHosts.${syncDomain}.extraConfig = ''
    reverse_proxy http://${bindAddress}
  '';

  home-manager.users.jungblee.home.packages = [ avenPackage ];

  environment.systemPackages = [ hostSetupAven ];
}
