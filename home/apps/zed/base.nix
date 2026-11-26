{ lib, ... }:
let
  inherit (import ../../language-policy.nix) ruffSettings tySettings;
in
{
  # Zed Remote reads the remote host's main settings rather than a workstation
  # client's. The shared capsule therefore owns only the language/runtime half
  # across hosts; Jungblee's workstation role supplies the graphical package.
  programs.zed-editor = {
    enable = true;
    package = lib.mkDefault null;
    mutableUserSettings = true;

    userSettings = {
      # Enable LSP-supplied folding globally so `# region` / `# endregion`
      # markers (via custom-code-folding) and Python docstring/region folds
      # (via ty) work across languages.
      document_folding_ranges = "on";

      languages = {
        Nix = {
          language_servers = [
            "nixd"
            "custom-code-folding"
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
          show_completions_on_input = true;
          language_servers = [
            "ty"
            "ruff"
            "custom-code-folding"
            "!basedpyright"
            "!pyright"
            "!pylsp"
          ];
          formatter.language_server.name = "ruff";
          format_on_save = "on";
          code_actions_on_format."source.organizeImports.ruff" = true;
        };
      };

      lsp = {
        ty.settings = tySettings;
        ruff.initialization_options.settings = ruffSettings;
        custom-code-folding.initialization_options = {
          include_defaults = true;
          patterns = [
            {
              name = "hash-region";
              start = ''^\s*#\s*region\b\s*(?P<label>.*?)\s*$'';
              end = ''^\s*#\s*endregion\b'';
            }
          ];
        };
      };
    };
  };
}
