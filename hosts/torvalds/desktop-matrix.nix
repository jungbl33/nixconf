{
  config,
  lib,
  pkgs,
  ...
}:
let
  niriSession = lib.getExe' config.programs.niri.package "niri-session";
  hyprlandSession = lib.getExe' config.programs.hyprland.package "start-hyprland";

  sessionDefinitions = [
    {
      id = "niri-noctalia";
      name = "Niri + Noctalia";
      desktopNames = "niri";
      compositor = "niri";
      shell = "noctalia";
      command = niriSession;
    }
    {
      id = "niri-dms";
      name = "Niri + DMS";
      desktopNames = "niri";
      compositor = "niri";
      shell = "dms";
      command = niriSession;
    }
    {
      id = "hyprland-noctalia";
      name = "Hyprland + Noctalia";
      desktopNames = "Hyprland";
      compositor = "hyprland";
      shell = "noctalia";
      command = hyprlandSession;
    }
    {
      id = "hyprland-dms";
      name = "Hyprland + DMS";
      desktopNames = "Hyprland";
      compositor = "hyprland";
      shell = "dms";
      command = hyprlandSession;
    }
  ];

  sessions = map (
    definition:
    let
      launcherScript = ''
        set -eu

        export NIXCONF_DESKTOP_SHELL=${lib.escapeShellArg definition.shell}
        exec ${lib.escapeShellArg definition.command}
      '';
      launcher = pkgs.writeShellScript "start-${definition.id}" launcherScript;
      desktopEntry = ''
        [Desktop Entry]
        Name=${definition.name}
        Comment=Torvalds experimental ${definition.compositor} session with ${definition.shell}
        Exec=${launcher}
        TryExec=${launcher}
        Type=Application
        DesktopNames=${definition.desktopNames};
      '';
    in
    definition
    // {
      inherit
        desktopEntry
        launcher
        launcherScript
        ;
    }
  ) sessionDefinitions;

  sessionIds = map (session: session.id) sessions;

  desktopMatrixSessions =
    pkgs.runCommand "torvalds-desktop-matrix-sessions"
      {
        passthru = {
          providedSessions = sessionIds;
          sessionMetadata = builtins.listToAttrs (
            map (session: {
              name = session.id;
              value = {
                inherit (session)
                  compositor
                  desktopEntry
                  desktopNames
                  launcher
                  launcherScript
                  name
                  shell
                  ;
              };
            }) sessions
          );
        };
      }
      ''
        install -d "$out/share/wayland-sessions"
        ${lib.concatMapStringsSep "\n" (session: ''
          install -Dm444 ${pkgs.writeText "${session.id}.desktop" session.desktopEntry} \
            "$out/share/wayland-sessions/${session.id}.desktop"
        '') sessions}
      '';
in
{
  assertions = [
    {
      assertion = config.services.displayManager.sessionData.sessionNames == sessionIds;
      message = "The Torvalds desktop matrix must expose exactly its four selected sessions.";
    }
    {
      assertion = !(config.programs.dux-shell.systemd.enable or false);
      message = "The desktop matrix requires compositor-owned DMS startup.";
    }
  ];

  system.nixos.tags = [ "desktop-matrix" ];

  programs = {
    niri.withUWSM = false;

    hyprland = {
      enable = true;
      withUWSM = false;
    };

    dux-shell = {
      enable = true;
      systemd.enable = false;
      # Noctalia remains the sole writer for GTK, Qt, terminal, editor, and
      # application palettes while DMS is evaluated as a shell frontend.
      excludePackages = [ pkgs.matugen ];
    };

    steam.gamescopeSession.enable = lib.mkForce false;
  };

  services.displayManager = {
    noctalia-greeter = {
      # The CLI selector from the normal generation names the native Niri
      # session and would override the four friendly matrix names. With no
      # forced default, the greeter remembers the last selected combination.
      # On the first matrix login, select Niri + Noctalia explicitly because
      # filesystem discovery does not guarantee the displayed session order.
      greeter-args = lib.mkForce "";
    };

    sessionPackages = lib.mkForce [ desktopMatrixSessions ];
  };

  # Hyprland's generic Wayland session integration enables this PAM service.
  # Keep the Torvalds biometric boundary unchanged: DMS/swaylock remains
  # password-only while Noctalia continues to talk to fprintd directly.
  security.pam.services.swaylock.fprintAuth = false;

  home-manager.users.jungblee.nixconf.desktopMatrix.enable = true;

  xdg.portal.config.hyprland = {
    default = [
      "hyprland"
      "gtk"
    ];
    "org.freedesktop.impl.portal.Access" = [ "gtk" ];
    "org.freedesktop.impl.portal.FileChooser" = [ "gtk" ];
    "org.freedesktop.impl.portal.Notification" = [ "gtk" ];
    "org.freedesktop.impl.portal.ScreenCast" = [ "hyprland" ];
    "org.freedesktop.impl.portal.Screenshot" = [ "hyprland" ];
    "org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
  };

  xdg.terminal-exec.settings.hyprland = [ "com.mitchellh.ghostty.desktop" ];
}
