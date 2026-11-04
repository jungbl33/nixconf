{ config, ... }:
{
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

  programs.vesktop.vencord.settings.enabledThemes = [ "noctalia.theme.css" ];
  # Vesktop's themedSplash writes dynamic theme colors into settings.json via
  # temp-file rename, replacing Home Manager's symlink on launch. Force this
  # single entry so switches restore the declarative symlink without enabling
  # mutable settings or host-wide backups.
  home.file."${config.xdg.configHome}/vesktop/settings.json".force = true;
  # The community theme owns typography as well as colors.
  stylix.targets.vesktop.enable = false;
}
