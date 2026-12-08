{
  avenPackage,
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
  acmeEmail = "dlwjdqls0828@gmail.com";
  serverDataPath = "/home/jungblee/.local/state/aven/server/sync-server.sqlite";
  clientDataPath = "/home/jungblee/.local/state/aven/db.sqlite";
  tailscaleInterface = config.services.tailscale.interfaceName;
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
  ageRecipients = recipients: lib.unique (builtins.filter (lib.hasPrefix "age1") recipients);
  avenMcpPreflight = pkgs.writeShellApplication {
    name = "aven-mcp-preflight";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      status_json="$(${lib.escapeShellArg aven} sync status --json)"
      if ! jq -e '.state != "not-set-up" and (.server | type == "string" and length > 0)' \
        <<<"$status_json" >/dev/null; then
        printf 'aven-mcp: Orion client sync is not joined yet; run "host-setup-aven --join" first.\n' >&2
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
    };
    text = builtins.readFile ./host-setup-aven.sh;
  };
in
{
  # Scoped Cloudflare DNS-01 token (jungbl33.com Zone:Read + DNS:Edit) for
  # issuing a Let's Encrypt certificate without exposing public port 80/443.
  # Optional MCP enrollment adds bearer and Cloudflare Tunnel tokens for Grok Bot.
  age.secrets = {
    aven-cloudflare-dns = {
      file = ./aven-cloudflare-dns.age;
      owner = "root";
      group = "root";
      mode = "0400";
    };
  }
  // lib.optionalAttrs (mcpEnrollment != null) {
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
          builtins.length (ageRecipients mcpEnrollment.tokenRecipients) >= 1
          && builtins.length (ageRecipients mcpEnrollment.tunnelTokenRecipients) >= 1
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
      wantedBy = [ "multi-user.target" ];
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
      wants = [
        "network-online.target"
        "aven-mcp.service"
      ];
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = [
        mcpTunnelSecretPath
        mcpTokenSecretPath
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

  security.acme = {
    acceptTerms = true;
    defaults.email = acmeEmail;
    certs.${syncDomain} = {
      dnsProvider = "cloudflare";
      dnsResolver = "1.1.1.1:53";
      environmentFile = config.age.secrets.aven-cloudflare-dns.path;
      group = config.services.caddy.group;
    };
  };

  # Terminate TLS for the Tailscale-only custom domain and reverse proxy to the
  # loopback Aven sync server. Disable HTTP redirects so port 80 stays unused.
  services.caddy = {
    enable = true;
    openFirewall = false;
    virtualHosts.${syncDomain} = {
      useACMEHost = syncDomain;
      extraConfig = ''
        reverse_proxy http://${bindAddress}
      '';
    };
  };

  environment.systemPackages = [ hostSetupAven ];

  # Accept HTTPS only on the Tailscale interface so public ens3 stays closed on
  # ports 80, 443, 3746, and 3747.
  networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts = [ 443 ];
}
