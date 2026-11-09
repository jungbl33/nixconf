{
  appearance,
  communityThemeIds,
  noctaliaPackage,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  promptPolicy = import ../../../../users/jungblee/home/prompt-policy.nix {
    inherit lib pkgs;
  };

  noctaliaTemplateDirectory = "${noctaliaPackage}/share/noctalia/assets/templates";
  noctalia = lib.getExe noctaliaPackage;

  reloadBtop = pkgs.writeShellScript "reload-btop-theme" ''
    ${lib.getExe' pkgs.procps "pkill"} -SIGUSR2 -x btop || true
  '';
  reloadGhostty = pkgs.writeShellScript "reload-ghostty-theme" ''
    ${lib.getExe' pkgs.systemd "systemctl"} --user reload app-com.mitchellh.ghostty.service || true
  '';
  reloadHelix = pkgs.writeShellScript "reload-helix-theme" ''
    ${lib.getExe' pkgs.procps "pkill"} -USR1 -u "$USER" -x '(hx|\.hx-wrapped)' || true
  '';

  # Noctalia also writes GSettings asynchronously while resolving a theme.
  # Query the mode only when this terminal hook runs, after every local leaf
  # has rendered, so an earlier wallpaper transition cannot reapply stale mode.
  # The full GTK hook keeps GTK4/libadwaita on its native Adwaita structure,
  # while selecting the matching adw-gtk3 variant for legacy GTK3 clients.
  syncGtkAppearance = pkgs.writeShellScript "sync-noctalia-gtk-appearance" ''
    set -eu

    mode="$(${noctalia} msg theme-mode-get)"
    case "$mode" in
      dark|light) ;;
      *)
        echo "Noctalia returned an invalid resolved theme mode: $mode" >&2
        exit 1
        ;;
    esac

    export PATH=${lib.makeBinPath [ pkgs.glib ]}:$PATH
    exec ${lib.getExe pkgs.bash} ${lib.escapeShellArg "${noctaliaTemplateDirectory}/gtk/apply.sh"} \
      "$mode"
  '';

  # Noctalia 5.4 moved Starship out of its built-in templates. Keep the palette
  # with our prompt document; Noctalia still supplies and renders its colors.
  starshipTemplate = (pkgs.formats.toml { }).generate "noctalia-starship-template.toml" (
    promptPolicy
    // {
      palette = "noctalia";
      palettes.noctalia = lib.mapAttrs (_: color: "{{colors.terminal_${color}.default.hex}}") {
        blue = "normal_blue";
        red = "normal_red";
        green = "normal_green";
        yellow = "normal_yellow";
        cyan = "normal_cyan";
        magenta = "normal_magenta";
        white = "normal_white";
        black = "normal_black";
        rosewater = "bright_yellow";
        flamingo = "bright_red";
        pink = "bright_magenta";
        mauve = "normal_magenta";
        maroon = "bright_red";
        peach = "bright_yellow";
        teal = "normal_cyan";
        sky = "bright_cyan";
        sapphire = "bright_blue";
        lavender = "bright_magenta";
        text = "foreground";
        subtext1 = "normal_white";
        subtext0 = "bright_black";
        overlay2 = "bright_black";
        overlay1 = "bright_black";
        overlay0 = "normal_black";
        surface2 = "normal_black";
        surface1 = "normal_black";
        surface0 = "background";
        base = "background";
        mantle = "background";
        crust = "background";
      };
    }
  );

  noctaliaStateDirectory = "${config.xdg.stateHome}/noctalia";
  communityCacheDirectory = "${noctaliaStateDirectory}/community-templates";
  communityCacheInspectorSource = ./community-cache-ready.py;
  communityCacheInspector = pkgs.writeText "community-cache-ready.py" (
    builtins.readFile communityCacheInspectorSource
  );
  communityCacheInspectorSha256 = builtins.hashFile "sha256" communityCacheInspectorSource;
  starshipStatePath = "${noctaliaStateDirectory}/starship.toml";
  stagedStarshipPath = "${starshipStatePath}.next";
  publishStarship = lib.concatStringsSep " " [
    (lib.getExe' pkgs.coreutils "mv")
    "-f"
    "--"
    (lib.escapeShellArg stagedStarshipPath)
    (lib.escapeShellArg starshipStatePath)
  ];
  themeApplyReceiptPath = "${noctaliaStateDirectory}/theme-apply-receipt.json";
  stagedThemeApplyReceiptPath = "${themeApplyReceiptPath}.next";
  themeBootstrapStatusPath = "${noctaliaStateDirectory}/theme-bootstrap-status.json";
  publishThemeApplyReceipt = pkgs.writeShellScript "publish-noctalia-theme-apply-receipt" ''
    set -eu

    staged=${lib.escapeShellArg stagedThemeApplyReceiptPath}
    final=${lib.escapeShellArg themeApplyReceiptPath}
    status=${lib.escapeShellArg themeBootstrapStatusPath}
    publish="$(${lib.getExe' pkgs.coreutils "mktemp"} "$final.nixconf-publish.XXXXXX")"
    cleanup() {
      ${lib.getExe' pkgs.coreutils "rm"} -f -- "$publish"
    }
    trap cleanup EXIT

    frontier="$(${lib.getExe pkgs.python3} ${lib.escapeShellArg communityCacheInspector} \
      --frontier \
      ${lib.escapeShellArg communityCacheDirectory} \
      ${lib.escapeShellArgs communityThemeIds})"
    frontier_json="$(${lib.getExe' pkgs.coreutils "printf"} '%s' "$frontier" \
      | ${lib.getExe pkgs.jq} -Rsc 'split("\n") | map(select(length > 0)) | sort')"

    ${lib.getExe pkgs.jq} \
      --argjson frontier "$frontier_json" \
      --arg inspector_sha256 ${lib.escapeShellArg communityCacheInspectorSha256} \
      '. + { frontier: $frontier, inspector_sha256: $inspector_sha256 }' \
      "$staged" > "$publish"
    ${lib.getExe pkgs.jq} -e '
      (.schema == 1)
      and (.frontier | type == "array")
      and (.frontier == (.frontier | sort | unique))
      and (all(.frontier[]; type == "string" and test("^[A-Za-z0-9_.-]+:[0-9a-f]{64}$")))
      and (.inspector_sha256 | test("^[0-9a-f]{64}$"))
    ' "$publish" >/dev/null

    # This is the final local-template hook. Do not race Noctalia's wallpaper
    # transition with a per-GTK-leaf mode snapshot; sync the current resolved
    # mode only after GTK3 and GTK4 palette leaves are both rendered.
    ${lib.escapeShellArg (toString syncGtkAppearance)}

    ${lib.getExe' pkgs.coreutils "mv"} -f -T -- "$publish" "$final"
    ${lib.getExe' pkgs.coreutils "rm"} -f -- "$staged"

    # Once startup has proven that every selected generation crossed a full
    # request-to-terminal boundary, keep that proof correlated with later
    # normal palette receipts while the exact cache frontier is unchanged.
    # A changed frontier deliberately leaves the status stale/UNPROVEN.
    if [ ! -L "$status" ] && [ -f "$status" ] \
      && ${lib.getExe pkgs.jq} -e \
        --arg inspector_sha256 ${lib.escapeShellArg communityCacheInspectorSha256} \
        --argjson frontier "$frontier_json" '
          (.schema == 1)
          and (.inspector_sha256 == $inspector_sha256)
          and (.receipt_sha256 | type == "string" and test("^[0-9a-f]{64}$"))
          and (.frontier | type == "array")
          and (.frontier == (.frontier | sort | unique))
          and (all(.frontier[]; type == "string" and test("^[A-Za-z0-9_.-]+:[0-9a-f]{64}$")))
          and (.frontier == $frontier)
        ' "$status" >/dev/null 2>&1; then
      status_publish="$(${lib.getExe' pkgs.coreutils "mktemp"} "$status.nixconf-publish.XXXXXX")"
      receipt_sha256="$(${lib.getExe' pkgs.coreutils "sha256sum"} "$final" | ${lib.getExe' pkgs.coreutils "cut"} -d ' ' -f 1)"
      ${lib.getExe pkgs.jq} --arg receipt_sha256 "$receipt_sha256" \
        '.receipt_sha256 = $receipt_sha256' "$status" > "$status_publish"
      ${lib.getExe' pkgs.coreutils "mv"} -f -T -- "$status_publish" "$status"
    fi
    trap - EXIT
  '';

  qt5ThemePath = "${config.xdg.configHome}/qt5ct/colors/noctalia.conf";
  qt6ThemePath = "${config.xdg.configHome}/qt6ct/colors/noctalia.conf";
  applicationFontSize = toString config.stylix.fonts.sizes.applications;
  qt5Font = family: ''"${family},${applicationFontSize},-1,5,50,0,0,0,0,0"'';
  qt6Font = family: ''"${family},${applicationFontSize},-1,5,400,0,0,0,0,0,0,0,0,0,100,1"'';
  # Qt 6 uses OpenType weights and recognizes them only in its extended QFont
  # serialization; the shorter Qt 5 form is interpreted on the legacy scale.
  # Keep each qtct endpoint explicit so normal text cannot become weight 900.
  qt5Fonts = {
    fixed = qt5Font appearance.fonts.monospace;
    general = qt5Font appearance.fonts.sansSerif;
  };
  qt6Fonts = {
    fixed = qt6Font appearance.fonts.monospace;
    general = qt6Font appearance.fonts.sansSerif;
  };
  qtAppearance = colorSchemePath: {
    color_scheme_path = colorSchemePath;
    custom_palette = true;
    icon_theme = appearance.icons.light;
    standard_dialogs = "xdgdesktopportal";
    style = "Fusion";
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

  # Home Manager supplies reviewed template defaults. Noctalia remains the
  # runtime owner of its app-managed settings and may override these defaults
  # through the Templates UI.
  templatePolicy = {
    enable_builtin_templates = false;
    builtin_ids = [ ];
    # Noctalia has no wildcard. This reviewed inventory follows every
    # compatible consumer installed by the role while excluding templates
    # whose mutable roots or prerequisites are not yet under contract.
    enable_community_templates = true;
    community_ids = communityThemeIds;
    user = {
      nix_btop = {
        enabled = true;
        input_path = "${noctaliaTemplateDirectory}/btop/btop.theme";
        output_path = "${config.xdg.configHome}/btop/themes/noctalia.theme";
        post_hook = toString reloadBtop;
        index = 100;
      };
      nix_ghostty = {
        enabled = true;
        input_path = "${noctaliaTemplateDirectory}/ghostty/ghostty";
        output_path = "${config.xdg.configHome}/ghostty/themes/noctalia";
        post_hook = toString reloadGhostty;
        index = 200;
      };
      nix_gtk3 = {
        enabled = true;
        input_path = "${noctaliaTemplateDirectory}/gtk/gtk3.css";
        output_path = "${config.xdg.configHome}/gtk-3.0/noctalia.css";
        index = 300;
      };
      nix_gtk4 = {
        enabled = true;
        input_path = "${noctaliaTemplateDirectory}/gtk/gtk4.css";
        output_path = "${config.xdg.configHome}/gtk-4.0/noctalia.css";
        index = 310;
      };
      nix_helix = {
        enabled = true;
        input_path = "${noctaliaTemplateDirectory}/helix/helix.toml";
        output_path = "${config.xdg.configHome}/helix/themes/noctalia.toml";
        post_hook = toString reloadHelix;
        index = 400;
      };
      nix_niri = {
        enabled = true;
        input_path = "${noctaliaTemplateDirectory}/niri/niri.kdl";
        output_path = "${config.xdg.configHome}/niri/noctalia.kdl";
        index = 500;
      };
      nix_qt = {
        enabled = true;
        input_path = "${noctaliaTemplateDirectory}/qt/qtct.conf";
        output_path = [
          qt5ThemePath
          qt6ThemePath
        ];
        index = 600;
      };
      nix_starship = {
        enabled = true;
        input_path = toString starshipTemplate;
        output_path = stagedStarshipPath;
        post_hook = publishStarship;
        # Publish the complete prompt document after every other projection.
        index = 1000;
      };
      nix_apply_receipt = {
        enabled = true;
        input_path = ./apply-receipt.json;
        output_path = stagedThemeApplyReceiptPath;
        post_hook = toString publishThemeApplyReceipt;
        # Community templates run before the user-template batch. Within that
        # batch this receipt publishes last, after every projection and hook.
        index = 1100;
      };
    };
  };

in
{
  programs = {
    noctalia = {
      package = noctaliaPackage;
      settings = {
        shell.greeter_sync.auto_sync = true;
        theme.templates = templatePolicy;
      };
    };

    btop.settings.color_theme = "noctalia";
    # Keep Ghostty's syntax definition declarative without letting its module
    # claim Bat's root config, which the community theme hook must update.
    ghostty.installBatSyntax = false;
    bat.syntaxes.ghostty = {
      src = config.programs.ghostty.package;
      file = "share/bat/syntaxes/ghostty.sublime-syntax";
    };
    ghostty.settings.theme = "noctalia";
    helix.settings.theme = "noctalia";
    starship.configPath = starshipStatePath;
    # The official Discord community template renders three variants. Keep a
    # single color authority and select its broadly compatible Midnight leaf.
    vesktop.vencord.settings.enabledThemes = [ "noctalia.theme.css" ];
  };

  # Keep mutable-hook prerequisites and the GTK3 theme selected by the final
  # GTK appearance hook in the graphical user profile.
  home.packages = [
    pkgs.adw-gtk3
    pkgs.glib
    pkgs.jq
  ];

  # Runtime evidence must use the same immutable inspector that the activated
  # session bootstrap embeds, never the mutable repository checkout.
  xdg.configFile."nixconf/community-cache-ready.py".source = communityCacheInspector;

  # Stable, Home Manager-owned roots select or include Noctalia-owned leaves.
  gtk.gtk2.enable = false;
  qt = {
    # Noctalia produces a qtct palette, not a Kvantum theme. Fusion consumes
    # that palette directly. Keep the complete native Qt endpoint here instead
    # of asking Stylix to select an unconfigured Kvantum style first.
    enable = true;
    platformTheme.name = "qtct";
    style.name = "Fusion";
    qt5ctSettings = {
      Appearance = qtAppearance qt5ThemePath;
      Fonts = qt5Fonts;
    };
    qt6ctSettings = {
      Appearance = qtAppearance qt6ThemePath;
      Fonts = qt6Fonts;
    };
  };

  stylix = {
    enable = true;
    autoEnable = false;
    # Home Manager shares the host package set; no module may mutate it through
    # an implicit per-user overlay.
    overlays.enable = false;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/${appearance.colorScheme}.yaml";
    # Ghostty 1.4 washes out translucent Dawn backgrounds on Torvalds.
    # Keep its background opaque and let Niri apply window transparency.
    opacity.terminal = 1.0;

    fonts = {
      monospace = {
        package = pkgs.sarasa-gothic;
        name = appearance.fonts.monospace;
      };
      sansSerif = {
        package = pkgs.sarasa-gothic;
        name = appearance.fonts.sansSerif;
      };
      serif = config.stylix.fonts.sansSerif;
      emoji = {
        package = pkgs.noto-fonts-color-emoji;
        name = appearance.fonts.emoji;
      };
    };

    cursor = {
      name = appearance.cursor.name;
      package = pkgs.maplestory-cursor;
      size = appearance.cursor.size;
    };

    icons = {
      enable = true;
      light = appearance.icons.light;
      package = pkgs.whitesur-icon-theme;
    };

    targets = {
      font-packages.enable = true;
      fontconfig.enable = true;
      ghostty = {
        enable = true;
        colors.enable = false;
      };
      gtk = {
        enable = true;
        colors.enable = false;
      };
      # The explicit qtct block above owns the complete endpoint. Stylix's
      # qtct target otherwise selects Kvantum even when its colors are disabled.
      qt.enable = false;
      # The community Discord theme owns both color and typography. Enabling
      # Stylix here would add a second Vencord stylesheet to the cascade.
      vesktop.enable = false;
    };
  };

  # Stylix's GTK color fragment is intentionally disabled, so Home Manager
  # owns these stable roots directly while Noctalia owns only the imported
  # palette leaves.
  xdg.configFile = {
    "gtk-3.0/gtk.css".text = ''
      @import url("noctalia.css");
    '';
    "gtk-4.0/gtk.css".text = ''
      @import url("noctalia.css");
    '';
  };

  wayland.windowManager.niri.settings = {
    cursor = {
      xcursor-theme = appearance.cursor.name;
      xcursor-size = appearance.cursor.size;
    };

    # The palette leaf is created after Niri starts. Optional includes remain
    # watched, so the first Noctalia render triggers a compositor reload.
    include = {
      _args = [ "noctalia.kdl" ];
      _props.optional = true;
    };
    environment.STARSHIP_CONFIG = config.programs.starship.configPath;
  };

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
