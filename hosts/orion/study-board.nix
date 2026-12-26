{ lib, pkgs, ... }:
let
  study = "/home/jungblee/Projects/study";
  port = "7310";
  tailscale = lib.getExe pkgs.tailscale;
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
      # Serve sets the caller's login; the server refuses every other one, so
      # sharing Orion or inviting someone to the tailnet does not open the board.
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

  # The server listens on loopback only. Serve adds HTTPS on the tailnet
  # address and keeps the Host header, which the server compares with Origin.
  systemd.services.study-board-tailscale-serve = {
    description = "Tailscale Serve for the study board";
    # Serve updates replace one shared config; do not race Rex's at boot.
    after = [
      "tailscaled.service"
      "rex-tailscale-serve.service"
    ];
    requires = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStartPre = "${tailscale} wait";
      ExecStart = "${tailscale} serve --bg --https=${port} http://127.0.0.1:${port}";
      ExecStop = "${tailscale} serve --https=${port} off";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };
}
