{
  flectarMailPackage,
  lib,
  pkgs,
  ...
}:
let
  fastmailService = "fastmail";
  fastmailAccount = "me@jungbl33.com";

  # Extend aerc's native Vaxis image viewer (full-resolution Kitty Graphics in
  # Ghostty) to decode image/gif and mislabeled application/octet-stream images,
  # falling back cleanly to aerc's standard no-filter screen for non-images.
  aercPackage = pkgs.aerc.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./aerc-inline-octet-stream-images.patch ];
  });

  hostSetupFastmail = pkgs.writeShellApplication {
    name = "host-setup-fastmail";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.libsecret
    ];
    text = ''
            # host-setup: Store Fastmail JMAP API tokens in gnome-keyring for Noctalia and aerc
            service_name=${lib.escapeShellArg fastmailService}
            account_name=${lib.escapeShellArg fastmailAccount}

            usage() {
              cat <<EOF
      Usage: host-setup-fastmail [--status] [--force] [--notify-only | --mail-only]

      Store Fastmail JMAP API tokens for $account_name in gnome-keyring using secret-tool
      (read-only Mail scope for Noctalia notifications, Mail + Submission scope for aerc).

      Options:
        --status       Check whether tokens are present in gnome-keyring (never prints secrets)
        --force        Prompt to overwrite tokens even if they are already stored
        --notify-only  Operate only on scope 'mail-notify' (Noctalia JMAP plugin)
        --mail-only    Operate only on scope 'mail' (aerc JMAP account)
        -h, --help     Show this help

      After storing tokens:
        - In Fastmail Desktop, disable in-app desktop notifications so Noctalia's
          JMAP plugin remains the single notification owner.
      EOF
            }

            scope_label() {
              case "$1" in
                mail-notify) printf 'Fastmail JMAP Notify (%s)' "$account_name" ;;
                mail) printf 'Fastmail JMAP Mail (%s)' "$account_name" ;;
              esac
            }

            has_token() {
              secret-tool lookup service "$service_name" scope "$1" account "$account_name" >/dev/null 2>&1
            }

            mode="setup"
            force=false
            notify_only=false
            mail_only=false

            while [[ $# -gt 0 ]]; do
              case "$1" in
                -h|--help)
                  usage
                  exit 0
                  ;;
                --status)
                  mode="status"
                  shift
                  ;;
                --force)
                  force=true
                  shift
                  ;;
                --notify-only)
                  notify_only=true
                  shift
                  ;;
                --mail-only)
                  mail_only=true
                  shift
                  ;;
                *)
                  printf 'host-setup-fastmail: unknown argument: %s\n' "$1" >&2
                  usage >&2
                  exit 2
                  ;;
              esac
            done

            if [[ "$notify_only" == "true" && "$mail_only" == "true" ]]; then
              printf 'host-setup-fastmail: --notify-only and --mail-only cannot be combined.\n' >&2
              exit 2
            fi

            scopes=("mail-notify" "mail")
            if [[ "$notify_only" == "true" ]]; then
              scopes=("mail-notify")
            elif [[ "$mail_only" == "true" ]]; then
              scopes=("mail")
            fi

            if [[ "$mode" == "status" ]]; then
              rc=0
              for scope in "''${scopes[@]}"; do
                label="$(scope_label "$scope")"
                if has_token "$scope"; then
                  printf '%s [scope=%s]: present\n' "$label" "$scope"
                else
                  printf '%s [scope=%s]: missing\n' "$label" "$scope"
                  rc=1
                fi
              done
              exit "$rc"
            fi

            for scope in "''${scopes[@]}"; do
              label="$(scope_label "$scope")"
              if has_token "$scope" && [[ "$force" == "false" ]]; then
                printf '%s [scope=%s] is already present in gnome-keyring (use --force to replace).\n' "$label" "$scope"
                continue
              fi
              printf 'Storing %s (scope=%s) in gnome-keyring...\n' "$label" "$scope"
              secret-tool store --label="$label" service "$service_name" scope "$scope" account "$account_name"
            done
    '';
  };
in
{
  home.packages = [
    hostSetupFastmail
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
      source-cred-cmd = "${pkgs.libsecret}/bin/secret-tool lookup service ${fastmailService} scope mail account ${fastmailAccount}";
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
