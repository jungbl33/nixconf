{ luciolePackage, niriPackage }:
{ lib, pkgs, ... }:
{
  programs.niri = {
    enable = true;
    package = niriPackage;
  };

  # niri-nix replaces the NixOS module, including its switch-time session
  # protection. Keep the running compositor and its imported PATH intact.
  systemd.user.services.niri = {
    restartIfChanged = false;
    enableDefaultPath = false;
  };

  networking.networkmanager.enable = true;
  # Restart NetworkManager in one step instead of stopping it before activation.
  systemd.services.NetworkManager.stopIfChanged = false;

  # niri-nix owns portal activation and the GNOME/GTK backends. This concrete
  # session owns the complete routing policy and registers Luciole for
  # FileChooser with GTK fallback.
  programs.niri.useNautilus = false;
  xdg.portal = {
    extraPortals = [ luciolePackage ];
    config.niri = {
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

  fonts.packages = with pkgs; [
    sarasa-gothic
    nerd-fonts.symbols-only
  ];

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
    # Niri discovers this helper on demand for X11 applications.
    xwayland-satellite
  ];
}
