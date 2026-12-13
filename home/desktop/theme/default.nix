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

  # Community downloads are asynchronous in Noctalia v5.7.0, and its ready
  # callback triggers a non-forced reload that sameInputs deduplicates away
  # after the initial pre-download render. Prepare mutable Bat/Fastfetch roots
  # and request `noctalia msg templates-apply` when missing template.toml files
  # appear on a cold cache. Independent from shell startup: failure never blocks
  # Noctalia liveness.
  applyCommunityThemes = pkgs.writeShellApplication {
    name = "apply-noctalia-community-themes";
    runtimeInputs = [
      pkgs.python3
    ];
    text = ''
      default_config_home=${lib.escapeShellArg config.xdg.configHome}
      default_state_home=${lib.escapeShellArg config.xdg.stateHome}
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

  normalizeHomeFileTarget =
    target:
    let
      absolute = if lib.hasPrefix "/" target then target else "${config.home.homeDirectory}/${target}";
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
  homeFileOverlaps =
    target:
    lib.any (file: file.enable && pathsOverlap target (normalizeHomeFileTarget file.target)) (
      builtins.attrValues config.home.file
    );
  mutableCommunityRoots = [
    "${config.xdg.configHome}/bat/config"
    "${config.xdg.configHome}/fastfetch/config.jsonc"
    "${config.xdg.configHome}/lazygit/config.yml"
    "${config.xdg.configHome}/yazi/theme.toml"
  ];
in
{
  programs.noctalia.settings = {
    shell.greeter_sync.auto_sync = true;
    # Home Manager supplies reviewed template defaults. Noctalia remains the
    # runtime owner of its app-managed settings and may override these defaults
    # through the Templates UI.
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
  home.packages = [
    pkgs.adw-gtk3
    pkgs.glib
    pkgs.jq
  ];

  # Start the independent community-theme maintenance worker after Noctalia
  # without tying shell startup or liveness to template maintenance.
  wayland.windowManager.niri.settings.spawn-at-startup = lib.mkAfter [
    [ (lib.getExe applyCommunityThemes) ]
  ];

  assertions = [
    {
      assertion = config.programs.btop.enable && config.programs.helix.enable;
      message = "Jungblee's workstation theme requires Btop and Helix from the shared Home environment.";
    }
    {
      assertion =
        config.programs.bat.enable
        && config.programs.fastfetch.enable
        && config.programs.lazygit.enable
        && config.programs.obsidian.enable
        && config.programs.vesktop.enable
        && config.programs.yazi.enable
        && config.programs.zed-editor.enable;
      message = "Noctalia community themes require every declared workstation consumer.";
    }
    {
      assertion =
        config.programs.bat.config == { }
        && !config.programs.ghostty.installBatSyntax
        && config.programs.fastfetch.settings == { }
        && config.programs.lazygit.settings == { }
        && config.programs.yazi.theme == { }
        && lib.all (target: !homeFileOverlaps target) mutableCommunityRoots;
      message = "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots.";
    }
    {
      assertion = config.programs.starship.settings == { } && config.programs.starship.presets == [ ];
      message = "Noctalia owns the complete Starship document; Home Manager settings and presets must stay empty.";
    }
  ];
}
