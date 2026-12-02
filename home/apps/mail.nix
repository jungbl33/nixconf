{
  flectarMailPackage,
  pkgs,
  ...
}:
let
  # Inspect mislabeled application/octet-stream (and gif/svg) attachments by
  # magic bytes: render images as Sixel for aerc's embedded Vaxis terminal
  # (re-encoded to Ghostty's Kitty Graphics Protocol), print text directly,
  # and summarize opaque binaries with :open/:save hints. Because aerc's `!`
  # filters close the embedded terminal immediately on EOF, hold the PTY open
  # after rendering an image (or page text/metadata through less) until aerc
  # tears down the part viewer.
  aercOctetStreamFilter = pkgs.writeShellApplication {
    name = "aerc-octet-stream-filter";
    runtimeInputs = [
      pkgs.chafa
      pkgs.coreutils
      pkgs.file
      pkgs.less
    ];
    text = ''
      tmp=$(mktemp)
      trap 'rm -f "$tmp"' EXIT
      cat > "$tmp"

      mime=$(file --brief --mime-type "$tmp" || true)
      show_metadata() {
        printf 'Attachment: %s\n' "''${AERC_FILENAME:-unknown}"
        printf 'Detected MIME: %s\n' "''${mime:-unknown}"
        printf 'Details: %s\n' "$(file --brief "$tmp" || true)"
        printf 'Size: %s bytes\n\n' "$(wc -c < "$tmp" | tr -d ' ')"
        printf 'Use :open to open with xdg-open or :save to save this attachment.\n'
      }

      page_or_print() {
        if [ -t 1 ]; then
          less -Rc
        else
          cat
        fi
      }

      case "$mime" in
        image/*)
          if chafa --animate=off --format=sixels --passthrough=none --size="''${COLUMNS:-80}x''${LINES:-24}" "$tmp"; then
            rm -f "$tmp"
            if [ -t 1 ]; then
              exec sleep infinity
            fi
          else
            show_metadata | page_or_print
          fi
          ;;
        text/* | application/json | application/xml)
          page_or_print < "$tmp"
          ;;
        *)
          show_metadata | page_or_print
          ;;
      esac
    '';
  };
  octetStreamFilterCmd = "! ${aercOctetStreamFilter}/bin/aerc-octet-stream-filter";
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
        # Keep image/* unset so Vaxis natively renders jpeg/png/bmp/tiff/webp
        # over Ghostty's Kitty Graphics Protocol. Route gif, svg, and generic
        # octet-stream parts through the magic-byte filter.
        "image/gif" = octetStreamFilterCmd;
        "image/svg+xml" = octetStreamFilterCmd;
        "application/octet-stream" = octetStreamFilterCmd;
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
