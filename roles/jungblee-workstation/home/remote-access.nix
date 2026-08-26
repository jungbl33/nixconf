{
  lib,
  pkgs,
  ...
}:
let
  ritchieRdp = pkgs.writeShellApplication {
    name = "ritchie-rdp";
    inheritPath = false;
    runtimeEnv.SDL_VIDEO_DRIVER = "wayland";
    text = ''
      if [ "$#" -ne 0 ]; then
        printf '%s\n' 'ritchie-rdp does not accept command-line arguments.' >&2
        exit 2
      fi

      exec ${lib.getExe' pkgs.freerdp "sdl-freerdp"} \
        /v:ritchie \
        /u:User \
        /d:RITCHIE \
        /sec:nla \
        /cert:tofu \
        /network:auto \
        +dynamic-resolution \
        +auto-reconnect \
        /auto-reconnect-max-retries:10 \
        /clipboard:direction-to:all,files-to:off \
        /sound:sys:pulse \
        /t:Ritchie \
        /wm-class:ritchie-rdp
    '';
  };
in
{
  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    settings.orion = {
      HostName = "91.200.242.43";
      User = "jungblee";
      ForwardAgent = true;
    };
  };

  home.packages = [ ritchieRdp ];

  xdg.desktopEntries.ritchie-rdp = {
    name = "Ritchie Remote Desktop";
    genericName = "Remote Desktop";
    comment = "Control Ritchie privately over Tailscale";
    exec = lib.getExe ritchieRdp;
    icon = "computer";
    terminal = false;
    startupNotify = true;
    categories = [
      "Network"
      "RemoteAccess"
    ];
    settings = {
      Keywords = "RDP;Remote Desktop;Windows;Tailscale;Ritchie;";
      StartupWMClass = "ritchie-rdp";
    };
  };
}
