{
  config,
  lib,
  pkgs,
  ...
}:
let
  communityThemeIds = import ./community-inventory.nix;
  communityThemeIdsCsv = lib.concatStringsSep "," communityThemeIds;
  noctalia = lib.getExe config.programs.noctalia.package;
  themeRuntimeScript = pkgs.writeText "theme-runtime.py" (builtins.readFile ./theme-runtime.py);

  # Prepare mutable Bat/Fastfetch roots expected by community hooks, and
  # request `noctalia msg templates-apply` when newly created roots or
  # cold-cache template.toml files appear (retained as a best-effort fallback
  # alongside upstream communityCacheStates tracking until clean-profile
  # workstation verification). Independent from shell startup: failure never
  # blocks Noctalia liveness.
  applyCommunityThemes = pkgs.writeShellApplication {
    name = "apply-noctalia-community-themes";
    runtimeInputs = [
      pkgs.python3
    ];
    text = ''
      default_config_home=${lib.escapeShellArg config.xdg.config.directory}
      default_state_home=${lib.escapeShellArg config.xdg.state.directory}
      config_home="''${XDG_CONFIG_HOME:-$default_config_home}"
      state_home="''${XDG_STATE_HOME:-$default_state_home}"

      exec python3 ${lib.escapeShellArg themeRuntimeScript} \
        --timeout-seconds 90 \
        --config-home "$config_home" \
        --state-dir "$state_home/noctalia" \
        --noctalia-bin ${lib.escapeShellArg noctalia} \
        --community-ids ${lib.escapeShellArg communityThemeIdsCsv} \
        "$@"
    '';
  };

  normalizeUserFileTarget =
    target:
    let
      absolute = if lib.hasPrefix "/" target then target else "${config.directory}/${target}";
      components = lib.splitString "/" absolute;
      normalized = lib.foldl' (
        stack: component:
        if component == "" || component == "." then
          stack
        else if component == ".." then
          if stack == [ ] then [ ] else lib.init stack
        else
          stack ++ [ component ]
      ) [ ] components;
    in
    "/${lib.concatStringsSep "/" normalized}";
  pathsOverlap =
    left: right: left == right || lib.hasPrefix "${left}/" right || lib.hasPrefix "${right}/" left;
  allUserFiles =
    builtins.attrValues config.files
    ++ builtins.attrValues config.xdg.config.files
    ++ builtins.attrValues config.xdg.data.files
    ++ builtins.attrValues config.xdg.cache.files
    ++ builtins.attrValues config.xdg.state.files;
  userFileOverlaps =
    target:
    lib.any (
      file: file.enable && pathsOverlap target (normalizeUserFileTarget file.target)
    ) allUserFiles;
  mutableCommunityRoots = [
    "${config.xdg.config.directory}/bat/config"
    "${config.xdg.config.directory}/fastfetch/config.jsonc"
    "${config.xdg.config.directory}/lazygit/config.yml"
    "${config.xdg.config.directory}/yazi/theme.toml"
  ];
  packageNames = map (pkg: pkg.pname or (lib.getName pkg)) config.packages;
  hasPkg = name: builtins.elem name packageNames;
in
{
  programs.noctalia.settings = {
    shell.greeter_sync.auto_sync = true;
    # Hjem supplies reviewed template defaults. Noctalia remains the runtime
    # owner of its app-managed settings and may override these defaults through
    # the Templates UI.
    theme.templates = {
      enable_builtin_templates = false;
      builtin_ids = [ ];
      # Noctalia has no wildcard. This reviewed inventory follows every
      # compatible consumer installed by the role while excluding templates
      # whose mutable roots or prerequisites are not yet under contract.
      enable_community_templates = true;
      community_ids = communityThemeIds;
    };
  };

  # Keep mutable-hook prerequisites and the GTK3 theme selected by the GTK
  # appearance hook in the graphical user profile.
  packages = [
    pkgs.adw-gtk3
    pkgs.glib
    pkgs.jq
  ];

  # Start the independent community-theme maintenance worker after Noctalia
  # without tying shell startup or liveness to template maintenance.
  programs.niri.spawnAtStartup = lib.mkAfter [
    [ (lib.getExe applyCommunityThemes) ]
  ];

  assertions = [
    {
      assertion = hasPkg "btop" && hasPkg "helix";
      message = "Jungblee's workstation theme requires Btop and Helix from the shared Hjem environment.";
    }
    {
      assertion =
        hasPkg "bat"
        && hasPkg "fastfetch-unwrapped"
        && hasPkg "lazygit"
        && hasPkg "obsidian"
        && hasPkg "vesktop"
        && hasPkg "yazi"
        && (builtins.any (name: lib.hasPrefix "zed-editor" name) packageNames);
      message = "Noctalia community themes require every declared workstation consumer.";
    }
    {
      assertion = lib.all (target: !userFileOverlaps target) mutableCommunityRoots;
      message = "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots.";
    }
    {
      assertion = !(config.xdg.config.files."starship.toml".enable or false);
      message = "Noctalia owns the complete Starship document; static Hjem starship.toml must stay disabled.";
    }
  ];
}
