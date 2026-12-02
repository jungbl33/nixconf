{
  flectarMailPackage,
  pkgs,
  ...
}:
let
  # Extend aerc's native Vaxis image viewer (full-resolution Kitty Graphics in
  # Ghostty) to decode image/gif and mislabeled application/octet-stream images,
  # falling back cleanly to aerc's standard no-filter screen for non-images.
  aercPackage = pkgs.aerc.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./aerc-inline-octet-stream-images.patch ];
  });
in
{
  home.packages = [
    # Official Fastmail Electron client (notifications disabled in-app so
    # Noctalia's JMAP service remains the single notification owner).
    pkgs.fastmail-desktop
    # Alpha Rust native JMAP client (kept alongside Fastmail Desktop & aerc).
    flectarMailPackage
    # Runtime helpers for secret-tool onboarding, aerc JMAP token lookup,
    # HTML rendering, and Noctalia's D-Bus notification delivery path.
    pkgs.libnotify
    pkgs.libsecret
    pkgs.w3m
  ];

  programs.aerc = {
    enable = true;
    package = aercPackage;
    extraConfig = {
      general = {
        # Store-backed accounts.conf contains no credentials (tokens come from
        # gnome-keyring via source-cred-cmd), so relax aerc's 0600 mode check.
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
      source-cred-cmd = "${pkgs.libsecret}/bin/secret-tool lookup service fastmail scope mail account me@jungbl33.com";
      outgoing = "jmap://";
      from = "jungblee <me@jungbl33.com>";
      default = "Inbox";
      cache-state = true;
      server-ping = "3m";
    };
  };

  programs.noctalia = {
    extraPackages = [
      pkgs.libnotify
      pkgs.libsecret
    ];
    # Omit plugins.source so Noctalia retains its built-in official, community,
    # and local (~/.local/share/noctalia/plugins) sources.
    settings.plugins.enabled = [ "jungblee/fastmail-jmap" ];
  };

  xdg.dataFile."noctalia/plugins/fastmail-jmap" = {
    source = ../desktop/noctalia/plugins/fastmail-jmap;
    recursive = true;
  };
}
