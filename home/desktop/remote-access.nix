{
  lib,
  pkgs,
  ...
}:
let
  # FreeRDP registers OpenH264 ahead of FFmpeg libavcodec
  # (libfreerdp/codec/h264.c), and OpenH264 misaligns YUV chroma stride on
  # Windows GPU-encoded H.264/AVC444 streams (AMDh264Encoder). Dropping
  # openh264 selects FFmpeg libavcodec while retaining WITH_GFX_H264=ON.
  # Enabling WITH_RDPEUDP activates client UDP multitransport so graphics
  # frames avoid TCP head-of-line stalls over Tailscale WAN latency.
  ritchieFreerdp = (pkgs.freerdp.override { openh264 = null; }).overrideAttrs (old: {
    cmakeFlags = (old.cmakeFlags or [ ]) ++ [
      (lib.cmakeBool "WITH_RDPEUDP" true)
    ];
  });

  ritchieRdp = pkgs.writeShellApplication {
    name = "ritchie-rdp";
    inheritPath = false;
    runtimeEnv.SDL_VIDEO_DRIVER = "wayland";
    text = ''
      if [ "$#" -ne 0 ]; then
        printf '%s\n' 'ritchie-rdp does not accept command-line arguments.' >&2
        exit 2
      fi

      exec ${lib.getExe' ritchieFreerdp "sdl-freerdp"} \
        /v:ritchie \
        /u:User \
        /d:RITCHIE \
        /sec:nla \
        /cert:tofu \
        /gfx:avc444 \
        /multitransport:udp \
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

    settings.vega = {
      HostName = "vega";
      User = "jungblee";
    };
  };

  home.packages = [
    ritchieFreerdp
    ritchieRdp
  ];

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
