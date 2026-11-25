{ lib, ... }:
let
  inherit (import ../../language-policy.nix) basedpyrightAnalysis ruffSettings;
in
{
  # Zed Remote reads the remote host's main settings, not Torvalds's. The
  # shared capsule therefore owns only the language/runtime half on both
  # hosts. Jungblee's workstation role supplies the graphical package.
  programs.zed-editor = {
    enable = true;
    package = lib.mkDefault null;
    mutableUserSettings = true;

    userSettings = {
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
          document_folding_ranges = "on";
          show_completions_on_input = true;
          language_servers = [
            "basedpyright"
            "python-autodoc-lsp"
            "ruff"
            "ty"
          ];
          formatter.language_server.name = "ruff";
          format_on_save = "on";
          code_actions_on_format."source.organizeImports.ruff" = true;
        };
      };

      lsp = {
        # Zed serializes this as one literal dotted JSON key. Helix uses a
        # nested form in home/apps/helix/base.nix, so only the semantic value is shared.
        basedpyright.settings."basedpyright.analysis" = basedpyrightAnalysis;
        ruff.initialization_options.settings = ruffSettings;

        # BasedPyright remains the diagnostic authority. ty diagnostics stay
        # off while Zed consumes its services, including docstring folding.
        ty.settings.diagnosticMode = "off";
      };
    };
  };
}
