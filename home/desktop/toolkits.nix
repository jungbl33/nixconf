{
  appearance,
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  qt5ThemePath = "${config.xdg.configHome}/qt5ct/colors/noctalia.conf";
  qt6ThemePath = "${config.xdg.configHome}/qt6ct/colors/noctalia.conf";
  applicationFontSize = toString config.stylix.fonts.sizes.applications;
  # Qt 6 uses OpenType weights and recognizes them only in its extended QFont
  # serialization; the shorter Qt 5 form is interpreted on the legacy scale.
  # Keep each qtct endpoint explicit so normal text cannot become weight 900.
  qt5Font = family: ''"${family},${applicationFontSize},-1,5,50,0,0,0,0,0"'';
  qt6Font = family: ''"${family},${applicationFontSize},-1,5,400,0,0,0,0,0,0,0,0,0,100,1"'';
  qtAppearance = colorSchemePath: {
    color_scheme_path = colorSchemePath;
    custom_palette = true;
    icon_theme = appearance.icons.light;
    standard_dialogs = "xdgdesktopportal";
    style = "Fusion";
  };
in
{
  # Stable, Home Manager-owned roots select or include Noctalia-owned leaves.
  gtk.gtk2.enable = false;
  qt = {
    # Noctalia produces a qtct palette, not a Kvantum theme. Fusion consumes
    # that palette directly. Keep the complete native Qt endpoint here instead
    # of asking Stylix to select an unconfigured Kvantum style first.
    enable = true;
    platformTheme.name = "qtct";
    style.name = "Fusion";
    qt5ctSettings = {
      Appearance = qtAppearance qt5ThemePath;
      Fonts = {
        fixed = qt5Font appearance.fonts.monospace;
        general = qt5Font appearance.fonts.sansSerif;
      };
    };
    qt6ctSettings = {
      Appearance = qtAppearance qt6ThemePath;
      Fonts = {
        fixed = qt6Font appearance.fonts.monospace;
        general = qt6Font appearance.fonts.sansSerif;
      };
    };
  };

  programs.noctalia.settings.theme.templates.user = {
    nix_gtk3 = {
      enabled = true;
      input_path = "${noctaliaTemplateDirectory}/gtk/gtk3.css";
      output_path = "${config.xdg.configHome}/gtk-3.0/noctalia.css";
      index = 300;
    };
    nix_gtk4 = {
      enabled = true;
      input_path = "${noctaliaTemplateDirectory}/gtk/gtk4.css";
      output_path = "${config.xdg.configHome}/gtk-4.0/noctalia.css";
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

  stylix.targets.gtk = {
    enable = true;
    colors.enable = false;
  };
  # The explicit qtct endpoint selects Fusion instead of Stylix's Kvantum.
  stylix.targets.qt.enable = false;

  # Stylix's GTK color fragment is intentionally disabled, so Home Manager
  # owns these stable roots directly while Noctalia owns only the imported
  # palette leaves.
  xdg.configFile = {
    "gtk-3.0/gtk.css".text = ''
      @import url("noctalia.css");
    '';
    "gtk-4.0/gtk.css".text = ''
      @import url("noctalia.css");
    '';
  };
}
