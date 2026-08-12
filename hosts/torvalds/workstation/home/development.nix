{ appearance }:
{ pkgs, ... }:
{
  home.packages = with pkgs; [
    basedpyright
    clang-tools
    ruff
    wl-clipboard
  ];

  # Home Manager contributes only the stable Zed baseline. Activation
  # reasserts these keys while leaving the rest of the settings file mutable.
  programs.zed-editor = {
    enable = true;
    package = pkgs.zed-editor;
    mutableUserSettings = true;
    extensions = [ "nix" ];

    userSettings = {
      helix_mode = true;
      relative_line_numbers = "enabled";
      show_whitespaces = "all";
      show_completions_on_input = true;
      snippet_sort_order = "top";
      cli_default_open_behavior = "existing_window";

      buffer_font_family = appearance.fonts.monospace;
      buffer_font_size = 13;

      ui_font_family = appearance.fonts.sansSerif;
      ui_font_size = 15;

      agent_font_size = 13;

      terminal = {
        font_family = appearance.fonts.monospace;
        font_size = 13;
      };

      languages = {
        Nix = {
          language_servers = [
            "nixd"
            "!nil"
          ];
          formatter.external = {
            command = "nixfmt";
            arguments = [ ];
          };
          format_on_save = "on";
        };
        Python = {
          hard_tabs = false;
          language_servers = [
            "basedpyright"
            "ruff"
          ];
        };
      };
    };
  };
  # Torvalds supplies editor backends, while each project owns its compiler,
  # checker versions, formatting policy, and language-specific build inputs.
  programs.helix = {
    settings.editor."clipboard-provider" = "wayland";

    languages = {
      language-server = {
        basedpyright = {
          command = "basedpyright-langserver";
          args = [ "--stdio" ];
        };
        ruff = {
          command = "ruff";
          args = [ "server" ];
        };
      };

      language = [
        {
          name = "python";
          language-servers = [
            "basedpyright"
            "ruff"
          ];
        }
      ];
    };
  };
}
