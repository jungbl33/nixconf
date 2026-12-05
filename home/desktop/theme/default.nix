{
  config,
  lib,
  pkgs,
  ...
}:
let
  protocol = import ./protocol.nix { inherit config lib pkgs; };
  inherit (protocol)
    applyCommunityThemes
    batConfigPath
    communityCacheInspector
    communityThemeIds
    fastfetchConfigPath
    publishThemeApplyReceipt
    stagedReceiptPath
    ;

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
    batConfigPath
    fastfetchConfigPath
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
      user = {
        nix_apply_receipt = {
          enabled = true;
          input_path = ./apply-receipt.json;
          output_path = stagedReceiptPath;
          post_hook = lib.getExe publishThemeApplyReceipt;
          # Community templates run before the user-template batch. Within that
          # batch this receipt publishes last, after every projection and hook.
          index = 1100;
        };
      };
    };
  };

  # Keep mutable-hook prerequisites and the GTK3 theme selected by the final
  # GTK appearance hook in the graphical user profile.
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

  # Runtime evidence must use the same immutable inspector that the activated
  # session bootstrap embeds, never the mutable repository checkout.
  xdg.configFile."nixconf/community-cache-ready.py".source = communityCacheInspector;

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
