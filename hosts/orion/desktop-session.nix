{ lib, pkgs, ... }:
let
  orionXfconf = pkgs.writeShellApplication {
    name = "orion-xfconf-apply";
    runtimeInputs = [ pkgs.xfconf ];
    text = ''
      xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/inactivity-on-ac -n -t uint -s 0
      xfconf-query -c xfce4-session -p /startup/ssh-agent/enabled -n -t bool -s false
    '';
  };
in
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
  # Autologin creates the GUI. T3 owns readiness and its explicitly enrolled
  # agenix bootstrap; unregistered hosts still require human unlock.
  services.displayManager = {
    defaultSession = "xfce";
    autoLogin = {
      enable = true;
      user = "jungblee";
    };
  };
  services.speechd.enable = false;
  # Keep GNOME Keyring's GCR SSH agent disabled so it cannot hijack SSH_AUTH_SOCK
  # from forwarded SSH sessions.
  services.gnome.gcr-ssh-agent.enable = false;
  fonts.packages = with pkgs; [
    noto-fonts-cjk-sans
    noto-fonts-color-emoji
  ];

  # Provide system-wide Xfce defaults before xfce4-session reads its startup
  # properties on first login, so ssh-agent stays disabled from boot 1.
  environment.etc = {
    "xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-power-manager.xml".text = ''
      <?xml version="1.1" encoding="UTF-8"?>
      <channel name="xfce4-power-manager" version="1.0">
        <property name="xfce4-power-manager" type="empty">
          <property name="inactivity-on-ac" type="uint" value="0"/>
        </property>
      </channel>
    '';
    "xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml".text = ''
      <?xml version="1.1" encoding="UTF-8"?>
      <channel name="xfce4-session" version="1.0">
        <property name="startup" type="empty">
          <property name="ssh-agent" type="empty">
            <property name="enabled" type="bool" value="false"/>
          </property>
        </property>
      </channel>
    '';
  };

  hjem.users.jungblee = {
    packages = [ pkgs.seahorse ];
    systemd.services.orion-xfconf = {
      description = "Reconcile Orion Xfce power-manager and ssh-agent xfconf properties";
      after = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      unitConfig.ConditionEnvironment = "DISPLAY";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe orionXfconf;
      };
    };
  };
}
