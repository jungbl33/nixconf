{
  config,
  lib,
  pkgs,
  ...
}:
let
  noctalia = lib.getExe config.programs.noctalia.package;
  niriusd = "${pkgs.nirius}/bin/niriusd";
  themeProtocol = import ./theme/protocol.nix { inherit config lib pkgs; };
in
{
  imports = [
    ./theme
  ];

  programs.noctalia = {
    enable = true;
    package = pkgs.noctalia;
    systemd.enable = false;
    settings = {
      # Noctalia follows wallpaper and theme changes, tinting with the
      # current palette's Surface color rather than a fixed light/dark color.
      backdrop = {
        enabled = true;
      };
      shell = {
        launch_apps_as_systemd_services = false;
        polkit_agent = true;
      };
      notification.enable_daemon = true;
      lockscreen = {
        enabled = true;
        # Keep the compositor lock and suspend in one ordered transaction.
        # Noctalia releases its logind delay inhibitor after ext-session-lock.
        lock_before_suspend = true;
      };
      wallpaper = {
        directory = "${config.home.homeDirectory}/Pictures/Wallpapers";
        directory_dark = "${config.home.homeDirectory}/Pictures/Wallpapers/dark";
        directory_light = "${config.home.homeDirectory}/Pictures/Wallpapers/light";
      };
      idle = {
        pre_action_fade_seconds = 2.0;
        behavior_order = [
          "lock"
          "screen-off"
        ];
        behavior = {
          lock = {
            enabled = true;
            timeout = 600;
            action = "lock";
          };
          screen-off = {
            enabled = true;
            timeout = 660;
            action = "screen_off";
          };
        };
      };
    };
  };

  # Keep startup ordering of the shell, its independent maintenance worker,
  # and the compositor helper identical to the existing session.
  wayland.windowManager.niri.settings = {
    spawn-at-startup = [
      [ noctalia ]
      [ (lib.getExe themeProtocol.applyCommunityThemes) ]
      [ niriusd ]
    ];
  };

  # App-managed settings.toml remains a later, mutable per-host layer.
  xdg.configFile."noctalia/10-shared-ui.toml".source = ./noctalia/10-shared-ui.toml;
}
