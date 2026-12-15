{
  config,
  jmapMailPluginPackage,
  lib,
  pkgs,
  ...
}:
let
  fastmailSessionUrl = "https://api.fastmail.com/jmap/session";
  fastmailNotifyTokenPath = "/run/agenix/fastmail-jmap-notify";
  fastmailMailTokenPath = "/run/agenix/fastmail-jmap-mail";

  aercPackage = pkgs.aerc.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ./aerc-inline-octet-stream-images.patch
      ./aerc-view-uid.patch
      # Ghostty sends SIGHUP until its child exits. Reloading here leaks pagers,
      # and a graceful Vaxis close can wait on a terminal that's already gone.
      ./aerc-no-sighup-reload.patch
    ];
  });

  aercOpenMail = pkgs.writeShellApplication {
    name = "aerc-open-mail";
    text = ''
      export AERC_OPEN_MAIL_GHOSTTY="''${AERC_OPEN_MAIL_GHOSTTY:-${lib.getExe config.programs.ghostty.package}}"
      export AERC_OPEN_MAIL_AERC="''${AERC_OPEN_MAIL_AERC:-${lib.getExe aercPackage}}"
      exec ${lib.escapeShellArg (lib.getExe pkgs.python3)} ${./aerc-open-mail.py} "$@"
    '';
  };
  # Stable profile path avoids depending on PATH (Niri starts Noctalia directly)
  # without coupling noctalia/config.toml to patched aerc derivation rebuilds.
  aercOpenMailPath = "${config.home.profileDirectory}/bin/aerc-open-mail";
in
{
  home.packages = [
    # Launch/focus patched aerc directly onto a clicked JMAP message UID.
    aercOpenMail
    pkgs.w3m
  ];

  programs.aerc = {
    enable = true;
    package = aercPackage;
    extraConfig = {
      general = {
        # Store-backed accounts.conf contains no credentials (tokens come from
        # agenix at /run/agenix/fastmail-jmap-mail via source-cred-cmd), so relax
        # aerc's 0600 mode check.
        unsafe-accounts-conf = true;
        default-save-path = "~/Downloads";
      };
      ui = {
        mouse-enabled = true;
      };
      viewer = {
        alternatives = "text/plain,text/html";
        html-inline-images = true;
      };
      filters = {
        "text/plain" = "colorize";
        "text/calendar" = "calendar";
        "message/delivery-status" = "colorize";
        "message/rfc822" = "colorize";
        # Leave image/* and application/octet-stream to aerc's Vaxis viewer.
        "text/html" = "${pkgs.w3m}/bin/w3m -I UTF-8 -T text/html -dump -o display_link_number=1";
      };
      openers = {
        "text/html" = "xdg-open";
        "image/*" = "xdg-open";
        "application/pdf" = "xdg-open";
        "application/octet-stream" = "xdg-open";
      };
    };
    extraAccounts.Fastmail = {
      source = "jmap+oauthbearer://me%40jungbl33.com@api.fastmail.com/jmap/session";
      source-cred-cmd = "${pkgs.coreutils}/bin/cat ${fastmailMailTokenPath}";
      outgoing = "jmap://";
      from = "jungblee <me@jungbl33.com>";
      default = "Inbox";
      cache-state = true;
      server-ping = "3m";
    };
  };

  programs.noctalia.settings = {
    plugins.enabled = [ "jungbl33/jmap-mail-notifier" ];
    plugin_settings."jungbl33/jmap-mail-notifier" = {
      session_url = fastmailSessionUrl;
      token_file = fastmailNotifyTokenPath;
      open_command = aercOpenMailPath;
      open_message_command = "${aercOpenMailPath} -- {id}";
    };
  };

  # Noctalia resolves entry points relative to the canonical plugin directory.
  # Use a fresh name so Home Manager can retire the old per-file links safely.
  xdg.dataFile."noctalia/plugins/jungbl33-jmap-mail-notifier".source = jmapMailPluginPackage;
}
