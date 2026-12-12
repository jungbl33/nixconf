{
  avenPackage,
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
  agenixRules = import ./aven-agenix-rules.nix;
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
  mcpTokenRecipients =
    if mcpEnrollment == null then
      [ ]
    else
      mcpEnrollment.tokenRecipients or agenixRules."aven-mcp-token.age".publicKeys;
  mcpTunnelRecipients =
    if mcpEnrollment == null then
      [ ]
    else
      mcpEnrollment.tunnelTokenRecipients or agenixRules."aven-mcp-tunnel-token.age".publicKeys;
  ageRecipients = recipients: lib.unique (builtins.filter (lib.hasPrefix "age1") recipients);
  syncJoinedJqFile = ../../profiles/aven-sync-joined.jq;
  avenMcpPreflight = pkgs.writeShellApplication {
    name = "aven-mcp-preflight";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      status_json="$(${lib.escapeShellArg aven} sync status --json)"
      jq_rc=0
      jq -ef ${lib.escapeShellArg syncJoinedJqFile} \
        <<<"$status_json" >/dev/null || jq_rc=$?
      if [[ "$jq_rc" -eq 0 ]]; then
        exit 0
      fi
      if [[ "$jq_rc" -eq 1 ]]; then
        printf 'aven-mcp: Orion client sync is not joined yet; run "host-setup-aven --join" first.\n' >&2
        exit 78
      fi
      printf 'aven-mcp: unexpected or malformed JSON from "aven sync status --json" (jq exit %s).\n' "$jq_rc" >&2
      exit 1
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
          builtins.length (ageRecipients mcpTokenRecipients) >= 1
          && builtins.length (ageRecipients mcpTunnelRecipients) >= 1
        );
      message = "Orion Aven MCP agenix enrollment requires an independent administrator age recovery recipient for both secrets.";
    }
  ];

  # Run Aven's end-to-end encrypted sync server on loopback once operator setup
  # creates its SQLite store. Running as jungblee keeps `aven server setup` and
  # the daemon on the same default state path without sudo.
  systemd.services = {
    aven-server = {
      description = "Aven end-to-end encrypted sync server";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = serverDataPath;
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

    # Serve Aven's Streamable HTTP MCP endpoint on loopback only once Orion's
    # client DB has joined sync and its bearer token is enrolled via agenix.
    aven-mcp = {
      description = "Aven Streamable HTTP MCP server (loopback)";
      after = [
        "network-online.target"
        "aven-server.service"
        "caddy.service"
      ];
      wants = [ "network-online.target" ];
      wantedBy = lib.optionals (mcpEnrollment != null) [ "multi-user.target" ];
      restartTriggers = lib.optional (mcpEnrollment != null) mcpEnrollment.tokenFile;
      unitConfig.ConditionPathExists = [
        mcpTokenSecretPath
        clientDataPath
      ];
      serviceConfig = {
        Type = "simple";
        User = "jungblee";
        Group = "users";
        Environment = "HOME=/home/jungblee";
        EnvironmentFile = mcpTokenSecretPath;
        ExecStartPre = lib.getExe avenMcpPreflight;
        ExecStart = lib.escapeShellArgs [
          aven
          "mcp"
          "--http"
          "--bind"
          mcpBindAddress
          "--sync"
        ];
        Restart = "on-failure";
        RestartSec = 5;
        RestartPreventExitStatus = [ 78 ];
        UMask = "0077";
        NoNewPrivileges = true;
        RestrictSUIDSGID = true;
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
      requires = [ "aven-mcp.service" ];
      wantedBy = lib.optionals (mcpEnrollment != null) [ "multi-user.target" ];
      restartTriggers = lib.optional (mcpEnrollment != null) mcpEnrollment.tunnelTokenFile;
      unitConfig.ConditionPathExists = [
        mcpTunnelSecretPath
        mcpTokenSecretPath
        clientDataPath
      ];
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
