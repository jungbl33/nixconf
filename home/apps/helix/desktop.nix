{
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  reloadHelix = pkgs.writeShellScript "reload-helix-theme" ''
    ${lib.getExe' pkgs.procps "pkill"} -USR1 -u "$USER" -x '(hx|\.hx-wrapped)' || true
  '';
in
{
  imports = [ ./base.nix ];

  # Clipboard transport is a graphical-host integration, not general Helix
  # behavior. Space-y/p/P already use this provider in Helix's default map.
  programs.helix = {
    settings.theme = "noctalia";
    extraPackages = [ pkgs.wl-clipboard ];
    settings.editor."clipboard-provider" = "wayland";
  };
  programs.noctalia.settings.theme.templates.user.nix_helix = {
    enabled = true;
    input_path = "${noctaliaTemplateDirectory}/helix/helix.toml";
    output_path = "${config.xdg.configHome}/helix/themes/noctalia.toml";
    post_hook = toString reloadHelix;
    index = 400;
  };
}
