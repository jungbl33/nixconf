{ avenPackage }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  aven = lib.getExe avenPackage;
  bindAddress = "127.0.0.1:3746";
  syncDomain = "orion.tailscale.jungbl33.com";
  acmeEmail = "dlwjdqls0828@gmail.com";
  serverDataPath = "/home/jungblee/.local/state/aven/server/sync-server.sqlite";
  tailscaleInterface = config.services.tailscale.interfaceName;
  hostSetupAven = pkgs.writeShellApplication {
    name = "host-setup-aven";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    runtimeEnv = {
      AVEN_BIN = aven;
      SYNC_DOMAIN = syncDomain;
      SERVER_DATA_PATH = serverDataPath;
    };
    text = builtins.readFile ./host-setup-aven.sh;
  };
in
{
  # Scoped Cloudflare DNS-01 token (jungbl33.com Zone:Read + DNS:Edit) for
  # issuing a Let's Encrypt certificate without exposing public port 80/443.
  age.secrets.aven-cloudflare-dns = {
    file = ./aven-cloudflare-dns.age;
    owner = "root";
    group = "root";
    mode = "0400";
  };

  # Run Aven's end-to-end encrypted sync server on loopback once operator setup
  # creates its SQLite store. Running as jungblee keeps `aven server setup` and
  # the daemon on the same default state path without sudo.
  systemd.services.aven-server = {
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
    globalConfig = ''
      auto_https disable_redirects
    '';
    virtualHosts.${syncDomain} = {
      useACMEHost = syncDomain;
      extraConfig = ''
        reverse_proxy http://${bindAddress}
      '';
    };
  };

  environment.systemPackages = [ hostSetupAven ];

  # Accept HTTPS only on the Tailscale interface so public ens3 stays closed on
  # ports 80, 443, and 3746.
  networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts = [ 443 ];
}
