{ pkgs, ... }:
{
  # Orion already has a connected Bochs virtual display. T3 streams its own
  # browser; LightDM/Xfce own the session without a desktop server port.
  services.xserver = {
    enable = true;
    videoDrivers = [ "modesetting" ];
    resolutions = [
      {
        x = 1280;
        y = 800;
      }
    ];
    desktopManager.xfce.enable = true;
    displayManager.lightdm = {
      enable = true;
      greeter.enable = false;
    };
  };
  services.displayManager = {
    defaultSession = "xfce";
    autoLogin = {
      enable = true;
      user = "jungblee";
    };
  };
  # Autologin creates the GUI; the user unlocks the encrypted keyring via SSH.
  services.gnome.gcr-ssh-agent.enable = false;
  fonts.packages = with pkgs; [
    noto-fonts-cjk-sans
    noto-fonts-color-emoji
  ];
  home-manager.users.jungblee = {
    home.packages = [ pkgs.seahorse ];
    xfconf.settings = {
      xfce4-power-manager."xfce4-power-manager/inactivity-on-ac" = {
        type = "uint";
        value = 0;
      };
      xfce4-session."startup/ssh-agent/enabled" = false;
    };
  };
}
