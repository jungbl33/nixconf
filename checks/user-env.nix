# Read-only projection over a host's jungblee user environment while hosts
# transition from Home Manager to Hjem.
{ lib }:
host:
let
  cfg = host.config;
  isHjem = (cfg ? hjem) && (cfg.hjem.users ? jungblee) && cfg.hjem.users.jungblee.enable;
  user = if isHjem then cfg.hjem.users.jungblee else cfg.home-manager.users.jungblee;
  homeDirectory = if isHjem then user.directory else user.home.homeDirectory;
  xdgConfigDir = if isHjem then user.xdg.config.directory else user.xdg.configHome;
  xdgStateDir = if isHjem then user.xdg.state.directory else user.xdg.stateHome;
  packages = if isHjem then user.packages else user.home.packages;
  nushellPackage =
    if isHjem then
      lib.findFirst (
        p: (lib.getName p) == "nushell"
      ) (throw "Missing nushell package in Hjem user") packages
    else
      user.programs.nushell.package;
  direnvPackage =
    if isHjem then
      lib.findFirst (
        p: (lib.getName p) == "direnv"
      ) (throw "Missing direnv package in Hjem user") packages
    else
      user.programs.direnv.package;
in
{
  inherit
    direnvPackage
    homeDirectory
    isHjem
    nushellPackage
    packages
    user
    xdgConfigDir
    xdgStateDir
    ;

  sessionVariables = if isHjem then user.environment.sessionVariables else user.home.sessionVariables;

  file = path: if isHjem then user.files.${path} or null else user.home.file.${path} or null;

  xdgConfigFile =
    path: if isHjem then user.xdg.config.files.${path} or null else user.xdg.configFile.${path} or null;

  xdgStateFile =
    path:
    if isHjem then
      user.xdg.state.files.${path} or null
    else
      user.home.file.".local/state/${path}" or null;

  xdgConfigFiles = if isHjem then user.xdg.config.files else user.xdg.configFile;

  # Relative path beneath $HOME for a managed file entry across both backends.
  relTarget = file: if isHjem then lib.removePrefix "${homeDirectory}/" file.target else file.target;

  nuConfigSource =
    if isHjem then
      user.xdg.config.files."nushell/config.nu".source
    else
      user.home.file."${user.programs.nushell.configDir}/config.nu".source;

  bashrcSource = (if isHjem then user.files.".bashrc" else user.home.file.".bashrc").source;

  sshRcSource = (if isHjem then user.files.".ssh/rc" else user.home.file.".ssh/rc").source;
}
