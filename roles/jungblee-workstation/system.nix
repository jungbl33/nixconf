{
  appearance,
  noctaliaGreeterPackage,
}:
{
  config,
  pkgs,
  ...
}:
let
  greeterUser = config.services.greetd.settings.default_session.user or null;
  greeterAccount = if greeterUser == null then { } else config.users.users.${greeterUser} or { };
in
{
  # The greeter is an unauthenticated process. It must never inherit the
  # privileges of a normal login account.
  assertions = [
    {
      assertion =
        greeterUser != null
        && greeterUser != ""
        && greeterUser != "root"
        && builtins.hasAttr greeterUser config.users.users
        && (greeterAccount.isSystemUser or false)
        && !(greeterAccount.isNormalUser or false);
      message = "Noctalia Greeter must run as an existing, non-root system user.";
    }
  ];

  programs.niri.enable = true;

  # niri-nix replaces the NixOS module, including its switch-time session
  # protection. Keep the running compositor and its imported PATH intact.
  systemd.user.services.niri = {
    restartIfChanged = false;
    enableDefaultPath = false;
  };

  networking.networkmanager.enable = true;
  # Restart NetworkManager in one step instead of stopping it before activation.
  systemd.services.NetworkManager.stopIfChanged = false;

  services.displayManager.noctalia-greeter = {
    enable = true;
    package = noctaliaGreeterPackage;
    greeter-args = "--session niri";

    settings = {
      appearance.scheme = "Synced";
      output.scale = 1;

      cursor = {
        theme = appearance.cursor.name;
        size = appearance.cursor.size;
        path = "${pkgs.maplestory-cursor}/share/icons";
      };
    };
  };

  # This trust decision belongs to the concrete capability that consumes the
  # cache, rather than to a repository-wide registry.
  nix.settings = {
    extra-substituters = [ "https://noctalia.cachix.org" ];
    extra-trusted-public-keys = [
      "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
    ];
    trusted-substituters = [ "https://noctalia.cachix.org" ];
  };

  i18n.inputMethod = {
    # niri-nix enables XDG autostart for window-manager sessions, and this
    # module publishes Fcitx's desktop entry. Niri must not start a duplicate.
    enable = true;
    type = "fcitx5";
    fcitx5 = {
      addons = with pkgs; [
        fcitx5-hangul
        fcitx5-mozc
        fcitx5-gtk
        qt6Packages.fcitx5-qt
      ];
      waylandFrontend = true;
      # Keep the declarative base profile while allowing writable dictionaries.
      ignoreUserConfig = false;
      settings = {
        inputMethod = {
          GroupOrder."0" = "Default";
          "Groups/0" = {
            Name = "Default";
            "Default Layout" = "kr-kr104";
            DefaultIM = "hangul";
          };
          "Groups/0/Items/0".Name = "keyboard-us";
          "Groups/0/Items/1".Name = "hangul";
          "Groups/0/Items/2".Name = "mozc";
        };
        globalOptions = {
          Hotkey.EnumerateSkipFirst = true;
          "Hotkey/TriggerKeys" = {
            # Niri maps the physical right Alt key to Hangul.  A non-modifier
            # trigger fires on press, so rapid typing cannot turn it into an
            # accidental Alt chord before Fcitx sees the release.
            "0" = "Hangul";
          };
        };
      };
    };
  };

  # niri-nix owns portal activation and both backends. This concrete session
  # owns only the complete routing policy, including the GTK file chooser.
  programs.niri.useNautilus = false;
  xdg.portal.config.niri = {
    default = [
      "gnome"
      "gtk"
    ];
    "org.freedesktop.impl.portal.Access" = [ "gtk" ];
    "org.freedesktop.impl.portal.FileChooser" = [ "gtk" ];
    "org.freedesktop.impl.portal.Notification" = [ "gtk" ];
    "org.freedesktop.impl.portal.ScreenCast" = [ "gnome" ];
    "org.freedesktop.impl.portal.Screenshot" = [ "gnome" ];
    "org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
  };

  # Ghostty itself is private to the paired graphical Home configuration.
  xdg.terminal-exec = {
    enable = true;
    package = pkgs.xdg-terminal-exec;
    settings = {
      niri = [ "com.mitchellh.ghostty.desktop" ];
      default = [ "com.mitchellh.ghostty.desktop" ];
    };
  };

  hardware = {
    bluetooth = {
      enable = true;
      powerOnBoot = true;
    };
    graphics.enable = true;
  };

  security = {
    polkit.enable = true;
    rtkit.enable = true;
    pam.services.greetd.enableGnomeKeyring = true;
  };

  services = {
    resolved.enable = true;
    # Keep basic desktop device support independent of GNOME or fingerprint support.
    udisks2.enable = true;
    gvfs.enable = true;
    printing.enable = true;
    # Firmware installation remains an explicit operator action.
    fwupd.enable = true;
    gnome.gnome-keyring.enable = true;
    upower.enable = true;
    pipewire = {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
    };
  };

  fonts.packages = with pkgs; [
    sarasa-gothic
    nerd-fonts.symbols-only
  ];

  environment.systemPackages = with pkgs; [
    # Niri discovers this helper on demand for X11 applications.
    xwayland-satellite
  ];
}
