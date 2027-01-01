{ pkgs }:
let
  zedSettings = builtins.fromJSON (builtins.readFile ../.zed/settings.json);
  helixLanguages = builtins.fromTOML (builtins.readFile ../.helix/languages.toml);

  projectExpressions = settings: {
    nixpkgs = settings.nixpkgs.expr;
    nixos = settings.options.nixos.expr;
    hjem = settings.options.hjem.expr;
  };
  zedExpressions = projectExpressions zedSettings.lsp.nixd.settings;
  helixExpressions = projectExpressions helixLanguages.language-server.nixd.config.nixd;
in
assert !(zedSettings.lsp.nixd.settings.options ? home-manager);
assert !(helixLanguages.language-server.nixd.config.nixd.options ? home-manager);
{
  editor-nixd-contract =
    pkgs.runCommand "editor-nixd-contract" { nativeBuildInputs = [ pkgs.nix ]; }
      ''
        export NIX_STATE_DIR="$TMPDIR/nix-state"
        compare_expressions() {
          local zed_parsed helix_parsed
          zed_parsed="$(nix-instantiate --parse -E "$2")" || return 1
          helix_parsed="$(nix-instantiate --parse -E "$3")" || return 1
          if test "$zed_parsed" != "$helix_parsed"; then
            echo "Zed and Helix disagree on the nixd $1 expression." >&2
            return 1
          fi
        }

        ${pkgs.lib.concatStringsSep "\n" (
          pkgs.lib.mapAttrsToList (
            key: expr:
            "compare_expressions ${
              pkgs.lib.escapeShellArgs [
                key
                expr
                helixExpressions.${key}
              ]
            }"
          ) zedExpressions
        )}
        touch "$out"
      '';

}
