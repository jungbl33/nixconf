{ appearance }:
{ pkgs, ... }:
{
  # clangd is a local capability of Jungblee's workstation role, used by both
  # Zed and CLI workflows. Python and Nix backends live in the shared editor
  # capsule because they also execute inside Zed Remote on Orion.
  home.packages = [ pkgs.clang-tools ];

  programs = {
    # This module owns the local Zed client. Language-server policy is shared
    # separately because the remote Zed server cannot read these settings.
    zed-editor = {
      package = pkgs.zed-editor;
      extensions = [
        "nix"
        "python-autodoc-lsp"
        "python-snippets"
      ];
      # The local client must not depend on non-interactive shell environment
      # capture. Orion's remote server resolves the same tools from the shared
      # user PATH instead.
      extraPackages = with pkgs; [
        basedpyright
        clang-tools
        nixd
        nixfmt
        ruff
        ty
      ];

      userSettings = {
        helix_mode = true;
        relative_line_numbers = "enabled";
        show_whitespaces = "all";
        # Zed cannot toggle spaces and tabs independently. Render spaces with
        # their ordinary blank glyph so only real tab characters stay visible.
        whitespace_map = {
          space = " ";
          tab = "→";
        };
        show_completions_on_input = true;
        show_edit_predictions = false;
        snippet_sort_order = "top";
        cli_default_open_behavior = "existing_window";

        buffer_font_family = appearance.fonts.monospace;
        buffer_font_size = 13;

        ui_font_family = appearance.fonts.sansSerif;
        ui_font_size = 15;

        agent_buffer_font_size = 13;
        agent_ui_font_size = 13;

        terminal = {
          font_family = appearance.fonts.monospace;
          font_size = 13;
        };

        # The standard variants keep editor, sidebar and toolbar surfaces
        # distinct. Niri supplies the ordinary window translucency.
        theme = {
          mode = "system";
          dark = "Noctalia Dark";
          light = "Noctalia Light";
        };
        active_pane_modifiers.border_size = 1.0;
      };
    };

    # Clipboard transport is a graphical-host integration, not general Helix
    # behavior. Space-y/p/P already use this provider in Helix's default map.
    helix = {
      extraPackages = [ pkgs.wl-clipboard ];
      settings.editor."clipboard-provider" = "wayland";
    };
  };
}
