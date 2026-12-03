{ grokBotPackage }:
{ lib, pkgs, ... }:
let
  hostSetupGrokBot = pkgs.writeShellApplication {
    name = "host-setup-grok-bot";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.procps
    ];
    runtimeEnv = {
      GROK_BOT_BIN = lib.getExe grokBotPackage;
      ROUTING_POLICY = "optional-on";
      USER_NAME = "jungblee";
    };
    text = builtins.readFile ../../profiles/host-setup-grok-bot.sh;
  };
in
{
  home-manager.users.jungblee = {
    home.packages = [
      grokBotPackage
      hostSetupGrokBot
      pkgs.google-chrome
    ];

    # Grok Bot signs in through an external browser on this same desktop.
    xdg.mimeApps = {
      enable = true;
      defaultApplications = {
        "text/html" = [ "google-chrome.desktop" ];
        "x-scheme-handler/http" = [ "google-chrome.desktop" ];
        "x-scheme-handler/https" = [ "google-chrome.desktop" ];
        "x-scheme-handler/grokbot" = [ "grok-bot.desktop" ];
        "x-scheme-handler/sand" = [ "grok-bot.desktop" ];
      };
    };
    # Reuse LightDM/Xfce's session startup; routing stays an app preference.
    xdg.autostart = {
      enable = true;
      entries = [ "${grokBotPackage}/share/applications/grok-bot.desktop" ];
    };
  };
}
