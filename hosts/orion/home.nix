{
  config,
  lib,
  pkgs,
  ...
}:
{
  # Orion has no dynamic theme provider, so Home Manager owns the complete
  # static Starship configuration for this host.
  programs.starship.settings = import ../../users/jungblee/home/prompt-policy.nix {
    inherit lib pkgs;
  };

  # Nix owns the runtime; npm owns this optional interactive CLI.
  home = {
    packages = [ pkgs.nodejs_22 ];
    sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];
  };
}
