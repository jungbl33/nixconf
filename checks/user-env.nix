# Read-only projection over a NixOS host's Hjem jungblee user environment.
{ lib }:
host:
let
  user = host.config.hjem.users.jungblee;
  homeDirectory = user.directory;
  xdgConfigDir = user.xdg.config.directory;
  xdgStateDir = user.xdg.state.directory;
  packages = user.packages;
  nushellPackage = lib.findFirst (
    p: (lib.getName p) == "nushell"
  ) (throw "Missing nushell package in Hjem user") packages;
  direnvPackage = lib.findFirst (
    p: (lib.getName p) == "direnv"
  ) (throw "Missing direnv package in Hjem user") packages;
in
{
  inherit
    direnvPackage
    homeDirectory
    nushellPackage
    packages
    user
    xdgConfigDir
    xdgStateDir
    ;

  isHjem = true;

  sessionVariables = user.environment.sessionVariables;

  file = path: user.files.${path} or null;

  xdgConfigFile = path: user.xdg.config.files.${path} or null;

  xdgStateFile = path: user.xdg.state.files.${path} or null;

  xdgConfigFiles = user.xdg.config.files;

  relTarget = file: lib.removePrefix "${homeDirectory}/" file.target;

  nuConfigSource = user.xdg.config.files."nushell/config.nu".source;

  bashrcSource = user.files.".bashrc".source;

  sshRcSource = user.files.".ssh/rc".source;
}
