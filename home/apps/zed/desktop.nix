{
  appearance,
  lib,
  pkgs,
  ...
}:
let
  # The local client must not depend on non-interactive shell environment
  # capture. Orion's remote server resolves the same tools from the shared
  # user PATH instead.
  zedExtraPackages = [
    pkgs.clang-tools
  ]
  ++ (import ../../language-policy.nix).sharedLanguageTools pkgs;

  wrappedZed = pkgs.symlinkJoin {
    name = "${lib.getName pkgs.zed-editor}-wrapped-${lib.getVersion pkgs.zed-editor}";
    paths = [ pkgs.zed-editor ];
    preferLocalBuild = true;
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/${pkgs.zed-editor.meta.mainProgram or "zeditor"}" \
        --suffix PATH : ${lib.escapeShellArg (lib.makeBinPath zedExtraPackages)}
    '';
    meta.mainProgram = pkgs.zed-editor.meta.mainProgram or "zeditor";
  };
in
{
  # clangd is a local capability of Jungblee's workstation role, used by both
  # Zed and CLI workflows. Python and Nix backends live in the shared editor
  # capsule because they also execute inside Zed Remote on Orion.
  packages = [
    pkgs.clang-tools
    wrappedZed
  ];

  # Merge local desktop preferences and extension auto-install declarations
  # into hjem/jungblee.nix's shared zed-settings-sync reconciliation.
  programs.zed-sync.settings = {
    auto_install_extensions = {
      nix = true;
      "custom-code-folding-lsp" = true;
    };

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
}
