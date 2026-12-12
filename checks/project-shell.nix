{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  hosts = [
    {
      name = "Neumann";
      host = neumann;
    }
    {
      name = "Orion";
      host = orion;
    }
    {
      name = "Torvalds";
      host = torvalds;
    }
    {
      name = "Turing";
      host = turing;
    }
  ];

  hostConfigs = map (
    entry:
    let
      home = entry.host.config.home-manager.users.jungblee;
      direnv = home.programs.direnv;
    in
    {
      inherit (entry) name;
      direnvOwnerOk =
        direnv.enable
        && direnv.nix-direnv.enable
        && direnv.enableNushellIntegration
        && !direnv.enableBashIntegration
        && !direnv.enableFishIntegration
        && !direnv.enableZshIntegration;
      nuConf = home.home.file."${home.xdg.configHome}/nushell/config.nu".source;
      bashrc = home.home.file.".bashrc".source;
      direnvLib = home.home.file."${home.xdg.configHome}/direnv/lib/hm-nix-direnv.sh".source;
    }
  ) hosts;

  direnvOwnerFailures = map (entry: entry.name) (
    builtins.filter (entry: !entry.direnvOwnerOk) hostConfigs
  );
in
if direnvOwnerFailures != [ ] then
  throw "Unexpected direnv integration ownership on: ${lib.concatStringsSep ", " direnvOwnerFailures}"
else
  pkgs.runCommand "project-shell-contract" { } ''
    ${lib.concatMapStringsSep "\n" (entry: ''
      if ! test -s ${lib.escapeShellArg (toString entry.direnvLib)}; then
        echo "${entry.name} is missing nix-direnv library hook" >&2
        exit 1
      fi
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- '/bin/direnv export json' \
        ${lib.escapeShellArg (toString entry.nuConf)}; then
        echo "${entry.name} Nushell config is missing direnv pre_prompt hook" >&2
        exit 1
      fi
      if ${pkgs.gnugrep}/bin/grep -Fq -- 'direnv hook' \
        ${lib.escapeShellArg (toString entry.bashrc)}; then
        echo "${entry.name} Bash config unexpectedly enables direnv hook" >&2
        exit 1
      fi
    '') hostConfigs}
    touch "$out"
  ''
