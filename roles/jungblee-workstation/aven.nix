{
  avenDesktopPackage,
  userName,
}:
{
  lib,
  pkgs,
  ...
}:
let
  hostSetupAven = pkgs.writeShellApplication {
    name = "host-setup-aven";
    runtimeInputs = [ pkgs.coreutils ];
    runtimeEnv = {
      AVEN_BIN = lib.getExe avenDesktopPackage;
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-aven.sh;
  };
in
{
  home-manager.users.${userName} = {
    home.packages = [ hostSetupAven ];
    wayland.windowManager.niri.settings.binds."Mod+A" = {
      _props = {
        repeat = false;
        hotkey-overlay-title = "Open Aven";
      };
      spawn = [ (lib.getExe avenDesktopPackage) ];
    };
  };
}
