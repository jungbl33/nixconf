{
  config,
  lib,
  pkgs,
  ...
}:
let
  study = "/home/jungblee/Projects/study";
  port = "7310";
  domain = "${config.networking.hostName}.tailscale.jungbl33.com";
  boardDomain = "board.${domain}";
  authGroup = config.services.tailscaleAuth.group;
  authSocket = config.services.tailscaleAuth.socketPath;
in
{
  # Browser editor for the .excalidraw files in the private study repository.
  # The server runs from that checkout, so neither its source nor any drawing
  # enters this repository or the Nix store. After changing it, rebuild as
  # board/README.md says and restart the unit; no switch is needed.
  home-manager.users.jungblee.systemd.user.services.study-board = {
    Unit = {
      Description = "Shared Excalidraw board for ~/Projects/study";
      # Both are build outputs that a fresh clone does not have.
      ConditionPathExists = [
        "${study}/board/node_modules/ws"
        "${study}/board/public/client.js"
      ];
    };

    Service = {
      ExecStart = lib.escapeShellArgs [
        (lib.getExe pkgs.nodejs-slim)
        "${study}/board/server.mjs"
        study
        port
      ];
      # Caddy forward_auth injects the verified Tailscale user header via
      # services.tailscaleAuth; the server refuses every other login, so sharing
      # Orion or inviting someone to the tailnet does not open the board.
      # Keep the address out of this public repo; no leading `-` so a missing
      # file fails the unit rather than starting without login checks.
      EnvironmentFile = "${study}/board/board.env";
      Restart = "always";
      RestartSec = 3;
      UMask = "0077";

      # The server trusts any local caller and runs npm code, so it sees only the study
      # directory of this home.
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = "tmpfs";
      BindPaths = [ study ];
      PrivateTmp = true;
    };

    Install.WantedBy = [ "default.target" ];
  };

  services.tailscaleAuth.enable = true;

  # Give Caddy access to the WhoIs auth socket; SupplementaryGroups on the unit
  # also forces a restart (not reload) so a running Caddy picks up the group.
  users.users.caddy.extraGroups = [ authGroup ];
  systemd.services.caddy = {
    wants = [ "tailscale-nginx-auth.socket" ];
    after = [ "tailscale-nginx-auth.socket" ];
    serviceConfig.SupplementaryGroups = [ authGroup ];
  };

  # The upstream unit bind-mounts /run/tailscale/tailscaled.sock by path, so
  # recreate it whenever tailscaled restarts and replaces the socket inode.
  systemd.services.tailscale-nginx-auth.partOf = [ "tailscaled.service" ];

  # The server listens on loopback only. Caddy terminates HTTPS on the wildcard
  # tailnet domain, injects the verified Tailscale user via WhoIs forward_auth,
  # and preserves Host so the server's WebSocket Origin check holds unchanged.
  services.caddy.virtualHosts.${boardDomain} = {
    useACMEHost = domain;
    extraConfig = ''
      forward_auth unix/${authSocket} {
        uri /auth
        header_up Remote-Addr {remote_host}
        header_up Remote-Port {remote_port}
        copy_headers {
          Tailscale-User>Tailscale-User-Login
        }
      }
      reverse_proxy http://127.0.0.1:${port}
    '';
  };
}
