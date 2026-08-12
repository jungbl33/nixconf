{ pkgs, ... }:
{
  # The FHS wrapper is an explicit compatibility boundary for extensions and
  # agent binaries downloaded by Zed rather than packaged by Nix.
  programs.zed-editor = {
    enable = true;
    package = pkgs.zed-editor;

    userSettings = {
      languages.Nix = {
        language_servers = [
          "nil"
          "!nixd"
        ];
        formatter = "language_server";
        format_on_save = "on";
      };

      lsp.nil.initialization_options.formatting.command = [
        "nixfmt"
      ];
    };
  };
  # Torvalds supplies editor backends, while each project owns its compiler,
  # checker versions, formatting policy, and language-specific build inputs.
  programs.helix = {
    extraPackages = with pkgs; [
      basedpyright
      clang-tools
      ruff
      wl-clipboard
    ];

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
