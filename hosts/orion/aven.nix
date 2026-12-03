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
    text = ''
            # host-setup: Initialize Aven sync server on Orion and start aven-server.service
            aven_bin=${lib.escapeShellArg aven}
            sync_domain=${lib.escapeShellArg syncDomain}
            server_data_path=${lib.escapeShellArg serverDataPath}

            usage() {
              cat <<EOF
      Usage: host-setup-aven [--status] [--force]

      Initialize Orion's encrypted Aven sync server (https://$sync_domain) as jungblee
      and start aven-server.service.

      Options:
        --status    Check $server_data_path and systemd units (exits non-zero if down)
        --force     Re-run 'aven server setup' even if the server SQLite DB already exists
        -h, --help  Show this help and post-setup steps
      EOF
            }

            run_as_root() {
              if [[ "$(id -u)" -eq 0 ]]; then
                "$@"
              else
                sudo "$@"
              fi
            }

            mode="setup"
            force=false

            while [[ $# -gt 0 ]]; do
              case "$1" in
                -h|--help)
                  usage
                  exit 0
                  ;;
                --status)
                  mode="status"
                  shift
                  ;;
                --force)
                  force=true
                  shift
                  ;;
                *)
                  printf 'host-setup-aven: unknown argument: %s\n' "$1" >&2
                  usage >&2
                  exit 2
                  ;;
              esac
            done

            if [[ "$mode" == "status" ]]; then
              rc=0
              if [[ -f "$server_data_path" ]]; then
                printf 'Server database: present (%s)\n' "$server_data_path"
              else
                printf 'Server database: missing (%s)\n' "$server_data_path"
                rc=1
              fi
              if ! systemctl is-active --quiet aven-server; then
                rc=1
              fi
              systemctl status "acme-$sync_domain" caddy aven-server --no-pager || true
              exit "$rc"
            fi

            if [[ "$(id -u)" -eq 0 ]]; then
              printf 'host-setup-aven: run as jungblee (not root) so %s stays user-owned.\n' "$server_data_path" >&2
              exit 1
            fi

            if [[ ! -f "$server_data_path" || "$force" == "true" ]]; then
              "$aven_bin" server setup --url "https://$sync_domain"
            else
              printf 'Aven server database already exists at %s (use --force to re-run setup).\n' "$server_data_path"
            fi

            if ! systemctl is-active --quiet aven-server; then
              run_as_root systemctl start aven-server
            fi
            systemctl status "acme-$sync_domain" caddy aven-server --no-pager || true
            printf "\nNext on your first workstation:\n  host-setup aven\n"
    '';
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
