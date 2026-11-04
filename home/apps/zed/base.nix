{ lib, ... }:
{
  # Zed Remote reads the remote host's main settings rather than a workstation
  # client's. The shared capsule therefore owns only the language/runtime half
  # across hosts; Jungblee's workstation role supplies the graphical package.
  programs.zed-editor = {
    enable = true;
    package = lib.mkDefault null;
    mutableUserSettings = true;
    userSettings = import ./base-settings.nix;
  };
}
