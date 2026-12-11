{
  config,
  lib,
  luciolePackage,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
in
{
  programs.luciole = {
    enable = true;
    package = luciolePackage;
    settings = {
      # Keep "auto" so Luciole tracks Noctalia's active palette in colors.toml.
      browser.color_scheme = "auto";
    };
  };

  programs.noctalia.settings.theme.templates.user.nix_luciole = {
    enabled = true;
    input_path = "${noctaliaTemplateDirectory}/luciole/colors.toml";
    output_path = "${config.xdg.configHome}/luciole/colors.toml";
    index = 700;
  };

  xdg.mimeApps.defaultApplications = {
    "inode/directory" = [ "dev.noctalia.luciole.desktop" ];
  };

  wayland.windowManager.niri.settings.window-rule = lib.mkAfter [
    {
      # Float FileChooser dialogs even when a requesting app omits xdg_foreign parent_window.
      match._props.app-id = "^dev\\.noctalia\\.luciole-chooser$";
      open-floating = true;
    }
  ];
}
