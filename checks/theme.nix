{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
}:
let
  neumannHome = neumann.config.home-manager.users.jungblee;
  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  turingHome = turing.config.home-manager.users.jungblee;

  workstationThemeTargets = [
    {
      name = "neumann";
      home = neumannHome;
      system = neumann;
    }
    {
      name = "torvalds";
      home = torvaldsHome;
      system = torvalds;
    }
    {
      name = "turing";
      home = turingHome;
      system = turing;
    }
  ];
in
{
  desktop-theme-contract =
    let
      hasExactPackage =
        expected: packages: lib.any (candidate: (candidate.outPath or null) == expected.outPath) packages;
      torvaldsGtk3RootText = (torvaldsHome.xdg.configFile."gtk-3.0/gtk.css" or { }).text or "";
      torvaldsQt5Settings = torvaldsHome.qt.qt5ctSettings or { };
      torvaldsQt6Settings = torvaldsHome.qt.qt6ctSettings or { };
      desktopThemeFailures = lib.concatMap (
        target:
        let
          inherit (target) name home system;
          interface = home.dconf.settings."org/gnome/desktop/interface" or { };
          qt5Settings = home.qt.qt5ctSettings or { };
          qt6Settings = home.qt.qt6ctSettings or { };
          homeEnvironment = home.home.sessionVariables;
          userEnvironment = home.systemd.user.sessionVariables;
          gtkThemeEnvironments = [
            system.config.environment.variables
            system.config.environment.sessionVariables
            system.config.systemd.globalEnvironment
            homeEnvironment
            userEnvironment
            (home.wayland.windowManager.niri.settings.environment or { })
          ];
          gtk3RootText = (home.xdg.configFile."gtk-3.0/gtk.css" or { }).text or "";
          gtk4RootText = (home.xdg.configFile."gtk-4.0/gtk.css" or { }).text or "";
          failures =
            lib.optional (
              !(home.gtk.enable && !home.gtk.gtk2.enable && home.gtk.gtk3.enable && home.gtk.gtk4.enable)
            ) "gtk-version-policy"
            ++ lib.optional (!system.config.programs.dconf.enable) "gtk-dconf-runtime"
            ++ lib.optional (
              !(
                home.gtk.theme == null
                && home.gtk.gtk3.theme == null
                && home.gtk.gtk4.theme == null
                && home.gtk.colorScheme == null
                && home.gtk.gtk3.colorScheme == null
                && home.gtk.gtk4.colorScheme == null
                && !(builtins.hasAttr "gtk-theme" interface)
                && !(builtins.hasAttr "color-scheme" interface)
              )
            ) "gtk-runtime-owner"
            ++ lib.optional (lib.any (
              environment: builtins.hasAttr "GTK_THEME" environment
            ) gtkThemeEnvironments) "gtk-global-override"
            ++ lib.optional (!hasExactPackage pkgs.adw-gtk3 home.home.packages) "adw-gtk3-package"
            ++ lib.optional (!hasExactPackage pkgs.glib home.home.packages) "gsettings-package"
            ++ lib.optional (
              !(
                lib.hasInfix ''@import url("noctalia.css");'' torvaldsGtk3RootText
                && gtk3RootText == torvaldsGtk3RootText
                && gtk4RootText == gtk3RootText
              )
            ) "gtk-root-css"
            ++ lib.optional (home.qt.style.package != null) "qt-style-package"
            ++ lib.optional (
              !(
                torvaldsQt5Settings != { }
                && torvaldsQt6Settings != { }
                && qt5Settings == torvaldsQt5Settings
                && qt6Settings == torvaldsQt6Settings
              )
            ) "qtct-appearance"
            ++ lib.optional (
              !(
                (homeEnvironment.QT_QPA_PLATFORMTHEME or null) == "qt5ct"
                && (homeEnvironment.QT_STYLE_OVERRIDE or null) == "Fusion"
                && (userEnvironment.QT_QPA_PLATFORMTHEME or null) == "qt5ct"
                && (userEnvironment.QT_STYLE_OVERRIDE or null) == "Fusion"
              )
            ) "qt-runtime-environment";
        in
        map (failure: "${name}:${failure}") failures
      ) workstationThemeTargets;
    in
    if desktopThemeFailures != [ ] then
      throw "Desktop theme contracts failed: ${lib.concatStringsSep ", " desktopThemeFailures}"
    else
      pkgs.runCommand "desktop-theme-contract" { } ''
        touch "$out"
      '';

  theme-projection-contract =
    let
      noctaliaTemplateInputs = lib.unique (
        lib.concatMap (
          target:
          map (template: "${template.input_path}") (
            builtins.attrValues target.home.programs.noctalia.settings.theme.templates.user
          )
        ) workstationThemeTargets
      );
      torvaldsGtkApplyScript = "${torvaldsHome.programs.noctalia.package}/share/noctalia/assets/templates/gtk/apply.sh";
      validatedNoctaliaConfig = torvaldsHome.xdg.configFile."noctalia/config.toml".source;
      niriStartupEntriesFor = home: home.wayland.windowManager.niri.settings.spawn-at-startup or [ ];
      communityThemeHelpers = builtins.filter (
        entry:
        entry != [ ] && builtins.match ".*apply-noctalia-community-themes.*" (builtins.head entry) != null
      ) (niriStartupEntriesFor torvaldsHome);
      communityThemeHelper = builtins.head (builtins.head communityThemeHelpers);
      noctaliaRuntimeHelperClosure = pkgs.closureInfo {
        rootPaths = [ communityThemeHelper ];
      };
      themeContractResultsFor =
        { name, home, ... }:
        let
          entries = niriStartupEntriesFor home;
          noctalia = lib.getExe home.programs.noctalia.package;
          noctaliaEntries = builtins.filter (entry: entry != [ ] && builtins.head entry == noctalia) entries;
          directForegroundEntries = builtins.filter (entry: entry == [ noctalia ]) entries;
          noctaliaUserServices = home.systemd.user.services or { };
          templates = home.programs.noctalia.settings.theme.templates;
          gtkApplyTemplate = templates.user.nix_gtk_apply or { };
          gtk3Index = templates.user.nix_gtk3.index or 0;
          gtk4Index = templates.user.nix_gtk4.index or 0;
          packageNames = map (package: package.pname or package.name or "") home.home.packages;
          consumers = {
            bat = home.programs.bat.enable;
            discord = home.programs.vesktop.enable;
            fastfetch = home.programs.fastfetch.enable;
            lazygit = home.programs.lazygit.enable;
            obsidian = home.programs.obsidian.enable;
            yazi = home.programs.yazi.enable;
            zed = home.programs.zed-editor.enable;
            zen-browser = builtins.elem "zen-browser" packageNames;
          };
          enabledConsumerIds = builtins.attrNames (lib.filterAttrs (_: enabled: enabled) consumers);
          helpers = builtins.filter (
            entry:
            entry != [ ] && builtins.match ".*apply-noctalia-community-themes.*" (builtins.head entry) != null
          ) entries;
        in
        [
          {
            label = "${name}: Noctalia systemd owner";
            assertion =
              !(
                (home.programs.noctalia.systemd.enable or false) || builtins.hasAttr "noctalia" noctaliaUserServices
              );
          }
          {
            label = "${name}: Noctalia foreground startup";
            assertion = builtins.length directForegroundEntries == 1 && builtins.length noctaliaEntries == 1;
          }
          {
            label = "${name}: community template consumers";
            assertion =
              templates.enable_community_templates
              &&
                (lib.sort builtins.lessThan enabledConsumerIds)
                == (lib.sort builtins.lessThan templates.community_ids);
          }
          {
            label = "${name}: community template runtime prerequisites";
            assertion = builtins.elem "jq" packageNames && builtins.elem "python3" packageNames;
          }
          {
            label = "${name}: Noctalia community helper startup";
            assertion = helpers == [ [ communityThemeHelper ] ];
          }
          {
            label = "${name}: GTK synchronous apply hook";
            assertion =
              (gtkApplyTemplate.enabled or false)
              && (gtkApplyTemplate.hook_async or true) == false
              && !(builtins.hasAttr "output_path" gtkApplyTemplate)
              && (gtkApplyTemplate.index or 0) > gtk3Index
              && (gtkApplyTemplate.index or 0) > gtk4Index
              && lib.hasInfix "/gtk/apply.sh' {{ mode }}" (gtkApplyTemplate.post_hook or "");
          }
          {
            label = "${name}: Vesktop theme writer and selector";
            assertion = home.programs.vesktop.vencord.settings.enabledThemes == [ "noctalia.theme.css" ];
          }
        ];
      failedThemeContracts = map (entry: entry.label) (
        builtins.filter (entry: !entry.assertion) (
          lib.concatMap themeContractResultsFor workstationThemeTargets
        )
      );
    in
    if failedThemeContracts != [ ] then
      throw "Theme projection contracts failed: ${lib.concatStringsSep ", " failedThemeContracts}"
    else
      pkgs.runCommand "theme-projection-contract"
        {
          THEME_RUNTIME_SCRIPT = ../home/desktop/theme/theme-runtime.py;
          THEME_RUNTIME_SHELL = pkgs.runtimeShell;
        }
        ''
          for template in ${lib.escapeShellArgs (noctaliaTemplateInputs ++ [ torvaldsGtkApplyScript ])}; do
            if ! test -s "$template"; then
              echo "Noctalia template is missing or empty: $template" >&2
              exit 1
            fi
          done

          # Force Noctalia's own build-time config validator to accept nix_gtk_apply.
          ${pkgs.gnugrep}/bin/grep -Fq 'nix_gtk_apply' ${validatedNoctaliaConfig}

          runtime_helper_closure=${lib.escapeShellArg "${noctaliaRuntimeHelperClosure}/store-paths"}
          candidate=${lib.escapeShellArg communityThemeHelper}
          if ! test -x "$candidate"; then
            echo "community-theme-helper is not executable: $candidate" >&2
            exit 1
          fi
          ${pkgs.gnugrep}/bin/grep -Eo \
            '/nix/store/[0-9a-z]{32}-[-A-Za-z0-9._+/@=,]+' \
            "$candidate" \
            | ${lib.getExe' pkgs.coreutils "sort"} -u > "$TMPDIR/runtime-paths"
          while IFS= read -r runtime_path; do
            runtime_root="$(${lib.getExe' pkgs.coreutils "printf"} '%s\n' "$runtime_path" \
              | ${lib.getExe' pkgs.coreutils "cut"} -d/ -f1-4)"
            case "$runtime_root" in
              /nix/store/*-source)
                echo "community-theme-helper leaks a source-tree runtime path: $runtime_path" >&2
                exit 1
                ;;
            esac
            test -e "$runtime_path"
            ${pkgs.gnugrep}/bin/grep -Fxq -- "$runtime_root" "$runtime_helper_closure"
          done < "$TMPDIR/runtime-paths"

          for gtk_theme in adw-gtk3 adw-gtk3-dark; do
            test -d ${lib.escapeShellArg "${pkgs.adw-gtk3}/share/themes"}/"$gtk_theme"
          done

          ${lib.getExe pkgs.python3} ${./theme-test.py}

          touch "$out"
        '';
}
