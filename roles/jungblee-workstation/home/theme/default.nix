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

  reloadBtop = pkgs.writeShellScript "reload-btop-theme" ''
    ${lib.getExe' pkgs.procps "pkill"} -SIGUSR2 -x btop || true
  '';
  reloadGhostty = pkgs.writeShellScript "reload-ghostty-theme" ''
    ${lib.getExe' pkgs.systemd "systemctl"} --user reload app-com.mitchellh.ghostty.service || true
  '';
  reloadHelix = pkgs.writeShellScript "reload-helix-theme" ''
    ${lib.getExe' pkgs.procps "pkill"} -USR1 -u "$USER" -x '(hx|\.hx-wrapped)' || true
  '';

  # The pinned GTK helper returns before touching gtk.css when invoked in this
  # mode. Run it once, after both palette leaves exist, to keep the desktop's
  # dark/light preference aligned with Noctalia.
  syncGtkAppearance = lib.concatStringsSep " " [
    (lib.getExe pkgs.bash)
    (lib.escapeShellArg "${noctaliaTemplateDirectory}/gtk/apply.sh")
    "--appearance-only"
    "{{ mode }}"
  ];

  starshipTemplate = pkgs.runCommand "noctalia-starship-template.toml" { } ''
    ${lib.getExe' pkgs.coreutils "cat"} ${
      (pkgs.formats.toml { }).generate "starship-policy.toml" (
        promptPolicy
        // {
          palette = "noctalia";
        }
      )
    } > "$out"
    ${lib.getExe' pkgs.coreutils "printf"} '\n' >> "$out"
    ${lib.getExe' pkgs.coreutils "cat"} \
      ${noctaliaTemplateDirectory}/starship/starship.toml \
      >> "$out"
  '';

  noctaliaStateDirectory = "${config.xdg.stateHome}/noctalia";
  starshipStatePath = "${noctaliaStateDirectory}/starship.toml";
  stagedStarshipPath = "${starshipStatePath}.next";
  publishStarship = lib.concatStringsSep " " [
    (lib.getExe' pkgs.coreutils "mv")
    "-f"
    "--"
    (lib.escapeShellArg stagedStarshipPath)
    (lib.escapeShellArg starshipStatePath)
  ];

  qt5ThemePath = "${config.xdg.configHome}/qt5ct/colors/noctalia.conf";
  qt6ThemePath = "${config.xdg.configHome}/qt6ct/colors/noctalia.conf";

  # Template topology is declarative. Noctalia remains the runtime owner of
  # palette, mode, wallpaper, and the generated leaves, but its Templates page
  # is not a second configuration surface for this host.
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
        post_hook = syncGtkAppearance;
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

  # The Fastfetch community hook parses and rewrites its mutable JSON root.
  # Its only non-core runtime dependency is declared with the projection.
  home.packages = [ pkgs.jq ];

  # Stable, Home Manager-owned roots select or include Noctalia-owned leaves.
  gtk.gtk2.enable = false;
  qt = {
    qt5ctSettings.Appearance = {
      color_scheme_path = qt5ThemePath;
      custom_palette = lib.mkForce false;
    };
    qt6ctSettings.Appearance = {
      color_scheme_path = qt6ThemePath;
      custom_palette = lib.mkForce false;
    };
  };

  stylix = {
    enable = true;
    autoEnable = false;
    # Home Manager shares the host package set; no module may mutate it through
    # an implicit per-user overlay.
    overlays.enable = false;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/${appearance.colorScheme}.yaml";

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
      qt = {
        enable = true;
        colors.enable = false;
      };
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
        && config.programs.yazi.theme == { };
      message = "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots.";
    }
    {
      assertion = config.programs.starship.settings == { } && config.programs.starship.presets == [ ];
      message = "Noctalia owns the complete Starship document; Home Manager settings and presets must stay empty.";
    }
  ];
}
