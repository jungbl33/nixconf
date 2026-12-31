{
  config,
  jmapMailPluginSource,
  lib,
  pkgs,
  ...
}:
let
  jmapSessionUrl = "https://mx.jungbl33.com/jmap/session";
  jmapUsername = "me@jungbl33.com";
  jmapNotifyTokenPath = "/run/agenix/jmap-mail-notify";
  jmapMailTokenPath = "/run/agenix/jmap-mail";
  iniFormat = pkgs.formats.ini { };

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
      export AERC_OPEN_MAIL_GHOSTTY="''${AERC_OPEN_MAIL_GHOSTTY:-${lib.getExe pkgs.ghostty}}"
      export AERC_OPEN_MAIL_AERC="''${AERC_OPEN_MAIL_AERC:-${lib.getExe aercPackage}}"
      exec ${lib.escapeShellArg (lib.getExe pkgs.python3)} ${./aerc-open-mail.py} "$@"
    '';
  };
  # Stable profile path avoids depending on PATH (Niri starts Noctalia directly)
  # without coupling noctalia/config.toml to patched aerc derivation rebuilds.
  aercOpenMailPath = "/etc/profiles/per-user/${config.user}/bin/aerc-open-mail";

  aercConf = iniFormat.generate "aerc.conf" {
    general = {
      # Store-backed accounts.conf contains no credentials (app passwords come from
      # agenix at /run/agenix/jmap-mail via source-cred-cmd), so relax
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

  aercAccountsAttrs = {
    Mail = {
      source = "jmap://me%40jungbl33.com@mx.jungbl33.com/jmap/session";
      source-cred-cmd = "${pkgs.coreutils}/bin/cat ${jmapMailTokenPath}";
      outgoing = "jmap://";
      from = "jungblee <me@jungbl33.com>";
      default = "Inbox";
      cache-state = true;
      server-ping = "3m";
    };
  };

  # Reject plaintext tokens at eval time BEFORE iniFormat.generate writes any
  # file into the world-readable Nix store.
  accountStrings = lib.concatMap (
    section: lib.filter builtins.isString (builtins.attrValues section)
  ) (builtins.attrValues aercAccountsAttrs);
  hasPlaintextMailToken = builtins.any (
    val:
    lib.hasInfix "app_" val
    || lib.hasInfix "API_" val
    || lib.hasInfix "fmu1-" val
    || builtins.match "^[a-z+]+://[^/:@]+:[^/@]+@.*" val != null
  ) accountStrings;
  aercAccounts =
    assert lib.assertMsg (
      !hasPlaintextMailToken
    ) "aerc accounts.conf must not contain plaintext credentials; use source-cred-cmd.";
    iniFormat.generate "accounts.conf" aercAccountsAttrs;
in
{
  packages = [
    aercPackage
    # Launch/focus patched aerc directly onto a clicked JMAP message UID.
    aercOpenMail
    pkgs.w3m
  ];

  xdg.config.files = {
    "aerc/aerc.conf".source = aercConf;
    "aerc/accounts.conf".source = aercAccounts;
  };

  programs.noctalia.settings = {
    plugins = {
      enabled = [ "jungbl33/jmap-mail-notifier" ];
      source = [
        {
          name = "jmap-mail";
          kind = "path";
          location = "${jmapMailPluginSource}";
          enabled = true;
        }
      ];
    };
    plugin_settings."jungbl33/jmap-mail-notifier" = {
      session_url = jmapSessionUrl;
      auth_mode = "basic";
      username = jmapUsername;
      token_file = jmapNotifyTokenPath;
      open_command = aercOpenMailPath;
      open_message_command = "${aercOpenMailPath} -- {id}";
    };
  };
}
