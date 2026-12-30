{ grokBotPackage }:
{ lib, pkgs, ... }:
let
  hostSetupGrokBot = import ../../profiles/grok-bot-setup.nix {
    inherit lib pkgs grokBotPackage;
    routingPolicy = "optional-on";
  };
in
{
  hjem.users.jungblee = {
    packages = [
      grokBotPackage
      hostSetupGrokBot
      pkgs.google-chrome
    ];

    # Grok Bot signs in through an external browser on this same desktop.
    xdg.mime-apps.default-applications = {
      "text/html" = [ "google-chrome.desktop" ];
      "x-scheme-handler/http" = [ "google-chrome.desktop" ];
      "x-scheme-handler/https" = [ "google-chrome.desktop" ];
      "x-scheme-handler/grokbot" = [ "grok-bot.desktop" ];
      "x-scheme-handler/sand" = [ "grok-bot.desktop" ];
    };

    # Reuse LightDM/Xfce's session startup; routing stays an app preference.
    xdg.config.files."autostart/grok-bot.desktop".source =
      "${grokBotPackage}/share/applications/grok-bot.desktop";
  };
}
