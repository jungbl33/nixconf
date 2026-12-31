{ pkgs, ... }:
let
  jsonFormat = pkgs.formats.json { };
  vesktopSettings = jsonFormat.generate "vesktop-settings.json" {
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
  vencordSettings = jsonFormat.generate "vencord-settings.json" {
    enabledThemes = [ "noctalia.theme.css" ];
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
in
{
  packages = [ pkgs.vesktop ];

  xdg.config.files = {
    # Vesktop's themedSplash writes dynamic theme colors into settings.json via
    # temp-file rename, replacing Hjem's symlink on launch. Clobber this single
    # entry so switches restore the declarative symlink without enabling
    # host-wide clobbering.
    "vesktop/settings.json" = {
      source = vesktopSettings;
      clobber = true;
    };
    "vesktop/settings/settings.json".source = vencordSettings;
  };
}
