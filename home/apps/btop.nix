{
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  reloadBtop = pkgs.writeShellScript "reload-btop-theme" ''
    ${lib.getExe' pkgs.procps "pkill"} -SIGUSR2 -x btop || true
  '';
in
{
  programs.btop.settings.color_theme = "noctalia";
  programs.noctalia.settings.theme.templates.user.nix_btop = {
    enabled = true;
    input_path = "${noctaliaTemplateDirectory}/btop/btop.theme";
    output_path = "${config.xdg.configHome}/btop/themes/noctalia.theme";
    post_hook = toString reloadBtop;
    index = 100;
  };
}
