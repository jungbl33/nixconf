{
  appearance,
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  qt5ThemePath = "${config.xdg.config.directory}/qt5ct/colors/noctalia.conf";
  qt6ThemePath = "${config.xdg.config.directory}/qt6ct/colors/noctalia.conf";
  applicationFontSize = toString appearance.fonts.applicationSize;
  # Qt 6 uses OpenType weights and recognizes them only in its extended QFont
  # serialization; the shorter Qt 5 form is interpreted on the legacy scale.
  # Keep each qtct endpoint explicit so normal text cannot become weight 900.
  qt5Font = family: ''"${family},${applicationFontSize},-1,5,50,0,0,0,0,0"'';
  qt6Font = family: ''"${family},${applicationFontSize},-1,5,400,0,0,0,0,0,0,0,0,0,100,1"'';

  gtkSettingsIni = ''
    [Settings]
    gtk-cursor-theme-name=${appearance.cursor.name}
    gtk-cursor-theme-size=${toString appearance.cursor.size}
    gtk-font-name=${appearance.fonts.sansSerif} ${applicationFontSize}
    gtk-icon-theme-name=${appearance.icons.light}
  '';

  mkQtctConf = colorSchemePath: fontFn: ''
    [Appearance]
    color_scheme_path=${colorSchemePath}
    custom_palette=true
    icon_theme=${appearance.icons.light}
    standard_dialogs=xdgdesktopportal
    style=Fusion

    [Fonts]
    fixed=${fontFn appearance.fonts.monospace}
    general=${fontFn appearance.fonts.sansSerif}
  '';

  cursorIndexTheme = ''
    [Icon Theme]
    Name=Default
    Comment=Default Cursor Theme
    Inherits=${appearance.cursor.name}
  '';
in
{
  # Expose cursor and Qt platform-theme/style defaults across interactive shells
  # and systemd user services (10-hjem.conf, .profile, .bashrc, env.nu).
  environment.sessionVariables = {
    XCURSOR_THEME = appearance.cursor.name;
    XCURSOR_SIZE = toString appearance.cursor.size;
    QT_QPA_PLATFORMTHEME = "qt5ct";
    QT_STYLE_OVERRIDE = "Fusion";
  };

  files.".icons/default/index.theme".text = cursorIndexTheme;
  xdg.data.files."icons/default/index.theme".text = cursorIndexTheme;

  # Hjem owns the stable GTK roots and non-color settings.ini while Noctalia
  # owns the imported palette leaves (noctalia.css) and runtime color-scheme/
  # gtk-theme via dconf/gsettings.
  xdg.config.files = {
    "gtk-3.0/gtk.css".text = ''
      @import url("noctalia.css");
    '';
    "gtk-4.0/gtk.css".text = ''
      @import url("noctalia.css");
    '';
    "gtk-3.0/settings.ini".text = gtkSettingsIni;
    "gtk-4.0/settings.ini".text = gtkSettingsIni;
    "qt5ct/qt5ct.conf".text = mkQtctConf qt5ThemePath qt5Font;
    "qt6ct/qt6ct.conf".text = mkQtctConf qt6ThemePath qt6Font;
  };

  programs.noctalia.settings.theme.templates.user = {
    nix_gtk3 = {
      enabled = true;
      input_path = "${noctaliaTemplateDirectory}/gtk/gtk3.css";
      output_path = "${config.xdg.config.directory}/gtk-3.0/noctalia.css";
      index = 300;
    };
    nix_gtk4 = {
      enabled = true;
      input_path = "${noctaliaTemplateDirectory}/gtk/gtk4.css";
      output_path = "${config.xdg.config.directory}/gtk-4.0/noctalia.css";
      index = 310;
    };
    # Hook-only synchronous barrier (no output_path, so Noctalia never skips it
    # on unchanged CSS) applying adw-gtk3/adw-gtk3-dark for the exact rendered
    # generation mode; color-scheme itself is owned by Noctalia's sync_color_scheme.
    nix_gtk_apply = {
      enabled = true;
      input_path = "${noctaliaTemplateDirectory}/gtk/gtk4.css";
      post_hook = "${lib.getExe pkgs.bash} '${noctaliaTemplateDirectory}/gtk/apply.sh' {{ mode }}";
      hook_async = false;
      index = 320;
    };
    nix_qt = {
      enabled = true;
      input_path = "${noctaliaTemplateDirectory}/qt/qtct.conf";
      output_path = [
        qt5ThemePath
        qt6ThemePath
      ];
      index = 600;
    };
  };
}
