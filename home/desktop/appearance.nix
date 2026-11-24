{
  appearance,
  config,
  pkgs,
  ...
}:
{
  stylix = {
    enable = true;
    autoEnable = false;
    # Home Manager shares the host package set; no module may mutate it through
    # an implicit per-user overlay.
    overlays.enable = false;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/${appearance.colorScheme}.yaml";

    fonts = {
      monospace = {
        package = pkgs.sarasa-gothic;
        name = appearance.fonts.monospace;
      };
      sansSerif = {
        package = pkgs.sarasa-gothic;
        name = appearance.fonts.sansSerif;
      };
      serif = config.stylix.fonts.sansSerif;
      emoji = {
        package = pkgs.noto-fonts-color-emoji;
        name = appearance.fonts.emoji;
      };
    };

    cursor = {
      name = appearance.cursor.name;
      package = pkgs.maplestory-cursor;
      size = appearance.cursor.size;
    };

    icons = {
      enable = true;
      light = appearance.icons.light;
      package = pkgs.whitesur-icon-theme;
    };

    targets = {
      font-packages.enable = true;
      fontconfig.enable = true;
    };
  };
}
