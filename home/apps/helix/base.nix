let
  inherit (import ../../language-policy.nix) helixLanguages;
in
{
  programs.helix = {
    enable = true;
    defaultEditor = true;
    settings = builtins.fromTOML (builtins.readFile ./config.toml);
    languages = helixLanguages;
  };
}
