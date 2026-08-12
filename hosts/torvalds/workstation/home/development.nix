{ pkgs, ... }:
{
  # Home Manager contributes only the stable Zed baseline. Activation
  # reasserts these keys while leaving the rest of the settings file mutable.
  programs.zed-editor = {
    enable = true;
    package = pkgs.zed-editor;
    mutableUserSettings = true;
    extensions = [ "nix" ];

    userSettings = {
      languages.Nix = {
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
    # Keep the clipboard commands explicit: plain yank/paste use Helix's
    # internal register, whereas Space-y/p/P must use the Wayland clipboard.
    settings.keys.normal.space = {
      y = "yank_to_clipboard";
      p = "paste_clipboard_after";
      P = "paste_clipboard_before";
    };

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
