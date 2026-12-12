{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  hosts = {
    inherit
      neumann
      orion
      torvalds
      turing
      ;
  };

  hostConfigs = lib.mapAttrsToList (
    name: host:
    let
      home = host.config.home-manager.users.jungblee;
      direnv = home.programs.direnv;
    in
    {
      inherit name;
      direnvOwnerOk =
        direnv.enable
        && direnv.nix-direnv.enable
        && direnv.enableNushellIntegration
        && !direnv.enableBashIntegration
        && !direnv.enableFishIntegration
        && !direnv.enableZshIntegration;
      nuConf = home.home.file."${home.programs.nushell.configDir}/config.nu".source;
      bashrc = home.home.file.".bashrc".source;
      direnvPackage = direnv.package;
      direnvFiles = builtins.attrValues (
        lib.filterAttrs (name: file: file.enable && lib.hasPrefix "direnv/" name) home.xdg.configFile
      );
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
    cat > .envrc <<'SH'
    if has nix_direnv_version && has use_flake; then
      export NIXCONF_PROJECT_SHELL=loaded
    fi
    SH

    ${lib.concatMapStringsSep "\n" (entry: ''
      (
        echo "Checking direnv integration on ${entry.name}"
        export HOME="$PWD/${entry.name}"
        export PATH="${lib.getBin entry.direnvPackage}/bin:$PATH"
        mkdir -p "$HOME"
        ${lib.concatMapStringsSep "\n" (file: ''
          mkdir -p "$HOME"/${lib.escapeShellArg (builtins.dirOf file.target)}
          ln -s ${lib.escapeShellArg (toString file.source)} "$HOME"/${lib.escapeShellArg file.target}
        '') entry.direnvFiles}
        direnv allow .

        ${lib.getExe pkgs.nushell} --no-config-file -c '
          source ${entry.nuConf}
          for hook in $env.config.hooks.pre_prompt { do --env $hook }
          if $env.NIXCONF_PROJECT_SHELL? != "loaded" {
            error make { msg: "Nushell did not load the project environment with nix-direnv" }
          }
        '

        # Interactive Bash runs PROMPT_COMMAND before reading the first line.
        ${lib.getExe pkgs.bashInteractive} --noprofile --rcfile ${entry.bashrc} -i \
          <<< '[[ ! -v NIXCONF_PROJECT_SHELL ]] || exit 1'
      )
    '') hostConfigs}
    touch "$out"
  ''
