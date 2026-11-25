{ userName }:
{ pkgs, ... }:
{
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

  home-manager.users.${userName}.wayland.windowManager.niri.settings.environment = {
    QT_IM_MODULE = "";
    QT_IM_MODULES = "wayland;fcitx";
    XMODIFIERS = "@im=fcitx";
  };
}
