{
  avenDesktopPackage,
  userName,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  syncJoinedJqFile = ../../profiles/aven-sync-joined.jq;
  hostSetupAven = pkgs.writeShellApplication {
    name = "host-setup-aven";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      AVEN_BIN = lib.getExe avenDesktopPackage;
      DAEMON_PROGRAM = "${config.home-manager.users.${userName}.home.profileDirectory}/bin/aven";
      USER_NAME = userName;
      SYNC_JOINED_JQ_FILE = syncJoinedJqFile;
    };
    text = builtins.readFile ./host-setup-aven.sh;
  };
in
{
  home-manager.users.${userName} = {
    home.packages = [
      avenDesktopPackage
      hostSetupAven
    ];
    # `aven daemon install` manages ~/.config/systemd/user/aven-daemon.service;
    # override only the stop timeout via a drop-in so mid-sync shutdown cannot
    # hang ~30s after the host tears down Tailscale and NetworkManager.
    xdg.configFile."systemd/user/aven-daemon.service.d/shutdown-timeout.conf".text = ''
      [Service]
      TimeoutStopSec=5s
    '';
    wayland.windowManager.niri.settings.binds."Mod+A" = {
      _props = {
        repeat = false;
        hotkey-overlay-title = "Open Aven";
      };
      spawn = [ (lib.getExe avenDesktopPackage) ];
    };
  };
}
