{ grokBotPackage }:
{ lib, pkgs, ... }:
let
  hostSetupGrokBot = import ../../profiles/grok-bot-setup.nix {
    inherit lib pkgs grokBotPackage;
    routingPolicy = "optional-on";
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
