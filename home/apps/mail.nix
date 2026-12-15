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

  # Extend aerc's native Vaxis image viewer (full-resolution Kitty Graphics in
  # Ghostty) to decode image/gif and mislabeled application/octet-stream images,
  # falling back cleanly to aerc's standard no-filter screen for non-images;
  # expose a global `:view-uid` command for external IPC jumps; and leave
  # SIGHUP at the OS default termination disposition instead of trapping it for
  # `:reload` so Ghostty window-close teardown kills aerc immediately without
  # looping reloads or deadlocking vaxis.Close() on DA1.
  aercPackage = pkgs.aerc.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ./aerc-inline-octet-stream-images.patch
      ./aerc-view-uid.patch
      ./aerc-no-sighup-reload.patch
    ];
  });

  aercOpenMail = pkgs.writeShellApplication {
    name = "aerc-open-mail";
    text = ''
      if [[ -z "''${AERC_OPEN_MAIL_GHOSTTY:-}" ]]; then
        export AERC_OPEN_MAIL_GHOSTTY=${lib.escapeShellArg (lib.getExe config.programs.ghostty.package)}
      fi
      if [[ -z "''${AERC_OPEN_MAIL_AERC:-}" ]]; then
        export AERC_OPEN_MAIL_AERC=${lib.escapeShellArg (lib.getExe aercPackage)}
      fi
      exec ${lib.escapeShellArg (lib.getExe pkgs.python3)} ${./aerc-open-mail.py} "$@"
    '';
  };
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
        # Leave image/* and application/octet-stream unset so patched aerc
        # renders standard and mislabeled image attachments natively via Vaxis
        # (Ghostty Kitty Graphics Protocol) at full resolution.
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

  programs.noctalia = {
    extraPackages = [
      aercOpenMail
    ];
    # Omit plugins.source so Noctalia retains its built-in official, community,
    # and local (~/.local/share/noctalia/plugins) sources.
    settings = {
      plugins.enabled = [ "jungbl33/jmap-mail-notifier" ];
      plugin_settings."jungbl33/jmap-mail-notifier" = {
        session_url = fastmailSessionUrl;
        token_file = fastmailNotifyTokenPath;
        open_command = "aerc-open-mail";
        open_message_command = "aerc-open-mail -- {id}";
      };
    };
  };

  xdg.dataFile."noctalia/plugins/jmap-mail-notifier" = {
    source = jmapMailPluginPackage;
    recursive = true;
  };
}
