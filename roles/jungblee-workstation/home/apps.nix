{
  grokBotPackage,
  t3CodeDesktopPackage,
  pkgs,
  ...
}:
{
  programs.obsidian = {
    enable = true;
    cli.enable = true;
  };

  programs.vesktop = {
    enable = true;
    settings = {
      appBadge = false;
      arRPC = true;
      checkUpdates = false;
      disableMinSize = true;
      minimizeToTray = false;
      hardwareAcceleration = true;
      discordBranch = "stable";
    };

    # These client mods deliberately retain deleted messages and expose
    # normally hidden metadata. Keep this account/privacy policy explicit.
    vencord.settings = {
      disableMinSize = true;
      plugins = {
        MessageLogger = {
          enabled = true;
          ignoreSelf = true;
        };
        AccountPanelServerProfile.enabled = true;
        BetterSettings.enabled = true;
        BetterFolders.enabled = true;
        FakeNitro.enabled = true;
        KeepCurrentChannel.enabled = true;
        PermissionFreeWill.enabled = true;
        PermissionViewer.enabled = true;
        ServerListIndicator.enabled = true;
        ShowHiddenChannels.enabled = true;
        ShowHiddenThings.enabled = true;
        ShowMeYourName.enabled = true;
        SilentTyping.enabled = true;
        TypingIndicator.enabled = true;
        VolumeBooster.enabled = true;
        WebKeybinds.enabled = true;
        WebScreenShareFixes.enabled = false;
        YoutubeAdblock.enabled = true;
        IgnoreActivities = {
          enabled = true;
          ignorePlaying = true;
        };
      };
    };
  };

  home.packages = with pkgs; [
    # Orion client; Local environment remains the user's app preference.
    t3CodeDesktopPackage
    grokBotPackage
    # Ritchie game-streaming client, alongside the shared Remmina client.
    moonlight-qt
    mission-center
    protonplus
    resources
    pwvucontrol
    p7zip
  ];

  xdg.mimeApps.defaultApplications = {
    "x-scheme-handler/grokbot" = [ "grok-bot.desktop" ];
    "x-scheme-handler/sand" = [ "grok-bot.desktop" ];
  };
}
