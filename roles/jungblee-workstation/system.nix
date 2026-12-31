{
  appearance,
  luciolePackage,
  niriPackage,
}:
{ lib, pkgs, ... }:
{
  programs.niri = {
    enable = true;
    package = niriPackage;
    useNautilus = false;
  };

  networking.networkmanager.enable = true;
  # Restart NetworkManager in one step instead of stopping it before activation.
  systemd.services.NetworkManager.stopIfChanged = false;

  # NixOS's programs.niri enables portal activation and the GNOME/GTK backends.
  # This concrete session owns the complete routing policy and registers Luciole
  # for FileChooser with GTK fallback.
  xdg.portal = {
    extraPortals = [ luciolePackage ];
    config.niri = lib.mkForce {
      default = [
        "gnome"
        "gtk"
      ];
      "org.freedesktop.impl.portal.Access" = [ "gtk" ];
      "org.freedesktop.impl.portal.FileChooser" = [
        "luciole"
        "gtk"
      ];
      "org.freedesktop.impl.portal.GlobalShortcuts" = [ "gnome" ];
      "org.freedesktop.impl.portal.Notification" = [ "gtk" ];
      "org.freedesktop.impl.portal.ScreenCast" = [ "gnome" ];
      "org.freedesktop.impl.portal.Screenshot" = [ "gnome" ];
      "org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
    };
  };

  # System-wide non-locking dconf defaults supply cursor, font, and icon theme
  # for GTK/Wayland apps across all interactive workstation accounts while
  # leaving color-scheme and gtk-theme free for Noctalia at runtime.
  programs.dconf = {
    enable = true;
    profiles.user.databases = [
      {
        settings."org/gnome/desktop/interface" = {
          cursor-size = lib.gvariant.mkInt32 appearance.cursor.size;
          cursor-theme = appearance.cursor.name;
          font-name = "${appearance.fonts.sansSerif} ${toString appearance.fonts.applicationSize}";
          icon-theme = appearance.icons.light;
        };
      }
    ];
  };

  # Install Qt5/Qt6 qtct platformtheme plugins and wire QT_PLUGIN_PATH system-wide
  # for all workstation users; Fusion is built into Qt without a style package.
  qt = {
    enable = true;
    platformTheme = "qt5ct";
  };

  # Ghostty itself is private to the paired graphical Hjem configuration.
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
    # services.gnome.gnome-keyring enables PAM gnome-keyring on `login` by
    # default, causing NixOS PAM to run `pam_unix.so` twice (`unix-early` +
    # `unix`). Noctalia's lockscreen authenticates against `login`, so keep
    # keyring unlock on `greetd` only to avoid double yescrypt verification.
    pam.services.login.enableGnomeKeyring = lib.mkForce false;
  };

  services = {
    resolved.enable = true;
    # Keep basic desktop device support independent of GNOME or fingerprint support.
    udisks2.enable = true;
    gvfs.enable = true;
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

  # Restart Polkit in one step instead of stopping it before activation, and
  # order fwupd behind Polkit so fwupd's authority check does not fail with
  # "PolicyKit daemon is not available". Disable the hourly background refresh
  # timer so transient LVFS/network errors cannot fail switch-to-configuration.
  systemd.services.polkit.stopIfChanged = false;
  systemd.services.fwupd = {
    wants = [ "polkit.service" ];
    after = [ "polkit.service" ];
  };
  systemd.services.fwupd-refresh = {
    wants = [ "polkit.service" ];
    after = [ "polkit.service" ];
  };
  systemd.timers.fwupd-refresh.enable = false;

  # Use the atomic nftables firewall backend instead of the sequential iptables
  # shell script that blocks sysinit.target for ~2.5-3.5s during boot.
  networking.nftables.enable = lib.mkDefault true;

  # Tailscale and Caddy handle network interfaces arriving asynchronously; avoid
  # blocking boot on NetworkManager-wait-online (~5.5-12s on Wi-Fi).
  systemd.services.NetworkManager-wait-online.enable = false;

  # Bound system and user service shutdown waits well below systemd's 90s default.
  systemd.settings.Manager.DefaultTimeoutStopSec = lib.mkDefault "15s";
  systemd.user.settings.Manager.DefaultTimeoutStopSec = lib.mkDefault "15s";

  fonts = {
    packages = with pkgs; [
      sarasa-gothic
      noto-fonts-color-emoji
      nerd-fonts.symbols-only
    ];
    fontconfig.defaultFonts = {
      monospace = [ appearance.fonts.monospace ];
      sansSerif = [ appearance.fonts.sansSerif ];
      serif = [ appearance.fonts.sansSerif ];
      emoji = [ appearance.fonts.emoji ];
    };
  };

  # Remap Caps Lock to Left Ctrl at the evdev layer via keyd so Niri, Ghostty,
  # fcitx5, Noctalia Greeter, and Linux TTYs all see a standard Left Ctrl key.
  # keyd's canonical spelling `layer(control)` emits KEY_LEFTCTRL without warnings.
  services.keyd = {
    enable = true;
    keyboards.default = {
      ids = lib.mkDefault [ "*" ];
      settings.main = {
        capslock = "layer(control)";
      };
    };
  };

  environment.systemPackages = with pkgs; [
    # Cursor, icon, and GTK3 base themes available across greeter and all users.
    adw-gtk3
    maplestory-cursor
    whitesur-icon-theme
    # Niri discovers this helper on demand for X11 applications.
    xwayland-satellite
  ];
}
