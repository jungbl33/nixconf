{
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  tomlFormat = pkgs.formats.toml { };
  baseHelixConfig = builtins.fromTOML (builtins.readFile ./config.toml);
  desktopHelixConfig = tomlFormat.generate "desktop-helix-config.toml" (
    lib.recursiveUpdate baseHelixConfig {
      # Clipboard transport is a graphical-host integration, not general Helix
      # behavior. Space-y/p/P already use this provider in Helix's default map.
      theme = "noctalia";
      editor."clipboard-provider" = "wayland";
    }
  );
  reloadHelix = pkgs.writeShellScript "reload-helix-theme" ''
    ${lib.getExe' pkgs.procps "pkill"} -USR1 -u "$USER" -x '(hx|\.hx-wrapped)' || true
  '';
in
{
  packages = [ pkgs.wl-clipboard ];

  xdg.config.files."helix/config.toml".source = lib.mkForce desktopHelixConfig;

  programs.noctalia.settings.theme.templates.user.nix_helix = {
    enabled = true;
    input_path = "${noctaliaTemplateDirectory}/helix/helix.toml";
    output_path = "${config.xdg.config.directory}/helix/themes/noctalia.toml";
    post_hook = toString reloadHelix;
    index = 400;
  };
}
