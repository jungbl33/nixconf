{ pkgs }:
let
  helperPackage = pkgs.writeShellApplication {
    name = "noctalia-wifi-helper";
    runtimeInputs = [
      pkgs.networkmanager
      pkgs.python3
    ];
    text = ''
      exec python3 ${./wifi-helper.py} "$@"
    '';
  };

  pluginSource = pkgs.runCommandLocal "noctalia-wifi-helper-plugin" { } ''
    mkdir -p "$out/wifi-helper/translations"
    cp ${./catalog.toml} "$out/catalog.toml"
    cp ${./wifi-helper/plugin.toml} "$out/wifi-helper/plugin.toml"
    cp ${./wifi-helper/widget.luau} "$out/wifi-helper/widget.luau"
    cp ${./wifi-helper/panel.luau} "$out/wifi-helper/panel.luau"
    cp ${./wifi-helper/translations/en.json} "$out/wifi-helper/translations/en.json"
  '';
in
{
  inherit helperPackage pluginSource;
}
