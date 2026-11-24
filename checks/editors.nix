{ pkgs }:
let
  zedSettings = builtins.fromJSON (builtins.readFile ../.zed/settings.json);
  helixLanguages = builtins.fromTOML (builtins.readFile ../.helix/languages.toml);

  zedNixd = zedSettings.lsp.nixd.settings;
  helixNixd = helixLanguages.language-server.nixd.config.nixd;
  projectExpressionContract = value: {
    nixpkgs.expr = value.nixpkgs.expr;
    options = {
      nixos.expr = value.options.nixos.expr;
      home-manager.expr = value.options.home-manager.expr;
    };
  };

in
{
  editor-nixd-contract = pkgs.runCommand "editor-nixd-contract" { } ''
    ${
      if projectExpressionContract zedNixd == projectExpressionContract helixNixd then
        ""
      else
        throw "Zed and Helix disagree on the nixd project expressions."
    }
    touch "$out"
  '';

}
