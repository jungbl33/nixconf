{
  config,
  lib,
  pkgs,
  ...
}:
let
  promptPolicy = import ../prompt-policy.nix {
    inherit lib pkgs;
  };
  noctaliaStateDirectory = "${config.xdg.state.directory}/noctalia";
  # Noctalia 5.4 moved Starship out of its built-in templates. Keep the palette
  # with our prompt document; Noctalia still supplies and renders its colors.
  starshipTemplate = (pkgs.formats.toml { }).generate "noctalia-starship-template.toml" (
    promptPolicy
    // {
      palette = "noctalia";
      palettes.noctalia = lib.mapAttrs (_: color: "{{colors.terminal_${color}.default.hex}}") {
        blue = "normal_blue";
        red = "normal_red";
        green = "normal_green";
        yellow = "normal_yellow";
        cyan = "normal_cyan";
        magenta = "normal_magenta";
        white = "normal_white";
        black = "normal_black";
        rosewater = "bright_yellow";
        flamingo = "bright_red";
        pink = "bright_magenta";
        mauve = "normal_magenta";
        maroon = "bright_red";
        peach = "bright_yellow";
        teal = "normal_cyan";
        sky = "bright_cyan";
        sapphire = "bright_blue";
        lavender = "bright_magenta";
        text = "foreground";
        subtext1 = "normal_white";
        subtext0 = "bright_black";
        overlay2 = "bright_black";
        overlay1 = "bright_black";
        overlay0 = "normal_black";
        surface2 = "normal_black";
        surface1 = "normal_black";
        surface0 = "background";
        base = "background";
        mantle = "background";
        crust = "background";
      };
    }
  );

  starshipStatePath = "${noctaliaStateDirectory}/starship.toml";
  stagedStarshipPath = "${starshipStatePath}.next";
  publishStarship = lib.concatStringsSep " " [
    (lib.getExe' pkgs.coreutils "mv")
    "-f"
    "--"
    (lib.escapeShellArg stagedStarshipPath)
    (lib.escapeShellArg starshipStatePath)
  ];
in
{
  # Noctalia owns the complete dynamic Starship document on workstations.
  xdg.config.files."starship.toml".enable = lib.mkForce false;
  environment.sessionVariables.STARSHIP_CONFIG = lib.mkForce starshipStatePath;

  programs.noctalia.settings.theme.templates.user.nix_starship = {
    enabled = true;
    input_path = toString starshipTemplate;
    output_path = stagedStarshipPath;
    post_hook = publishStarship;
    # Publish the complete prompt document after every other projection.
    index = 1000;
  };
}
