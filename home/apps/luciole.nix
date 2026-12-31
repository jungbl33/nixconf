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
    output_path = "${config.xdg.config.directory}/luciole/colors.toml";
    index = 700;
  };

  xdg.mime-apps.default-applications = {
    "inode/directory" = [ "dev.noctalia.luciole.desktop" ];
  };

  programs.niri.extraWindowRules = lib.mkAfter ''
    // Float FileChooser dialogs even when a requesting app omits xdg_foreign parent_window.
    window-rule {
        match app-id="^dev\\.noctalia\\.luciole-chooser$"
        open-floating true
    }
  '';
}
