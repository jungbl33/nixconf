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

  communityCacheInspector =
    (torvaldsHome.xdg.configFile."nixconf/community-cache-ready.py" or { }).source;
in
{
  desktop-theme-contract =
    let
      hasExactPackage =
        expected: packages: lib.any (candidate: (candidate.outPath or null) == expected.outPath) packages;
      gtkRootImportsPalette =
        text:
        let
          trivia = ''([[:space:]]|/\*([^*]|\*+[^*/])*\*+/)'';
          quotedPalette = ''("noctalia\.css"|'noctalia\.css')'';
          palette = ''(${quotedPalette}|url\([[:space:]]*(${quotedPalette}|noctalia\.css)[[:space:]]*\))'';
        in
        builtins.isString text
        && builtins.match "${trivia}*@import${trivia}+${palette}${trivia}*;${trivia}*" text != null;
      desktopThemeFailures = lib.concatMap (
        target:
        let
          inherit (target) name home system;
          interface = home.dconf.settings."org/gnome/desktop/interface" or { };
          qt5Settings = home.qt.qt5ctSettings or { };
          qt6Settings = home.qt.qt6ctSettings or { };
          qt5 = qt5Settings.Appearance or { };
          qt6 = qt6Settings.Appearance or { };
          portal = system.config.xdg.portal.config.niri;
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
          gtk3Root = home.xdg.configFile."gtk-3.0/gtk.css" or { };
          gtk4Root = home.xdg.configFile."gtk-4.0/gtk.css" or { };
          qtAppearanceValid =
            version: appearance:
            (appearance.style or null) == "Fusion"
            && (appearance.custom_palette or false)
            && (appearance.icon_theme or null) == "WhiteSur"
            && (appearance.standard_dialogs or null) == "xdgdesktopportal"
            &&
              (appearance.color_scheme_path or null)
              == "${home.xdg.configHome}/qt${version}ct/colors/noctalia.conf";
          qtFontsValid =
            version: settings:
            let
              fonts = settings.Fonts or { };
              fontMatches =
                family: font:
                let
                  fields = lib.splitString "," (lib.removePrefix "\"" (lib.removeSuffix "\"" font));
                  count = builtins.length fields;
                  # QFont interprets a short description's weight on the legacy scale.
                  normalWeight = if version == 6 && count >= 16 then "400" else "50";
                in
                builtins.isString font
                && count >= 10
                && count <= (if version == 5 then 11 else 17)
                && builtins.head fields == family
                && builtins.match ''12(\.0+)?'' (builtins.elemAt fields 1) != null
                && builtins.match "(-[0-9]+|0)" (builtins.elemAt fields 2) != null
                && builtins.elemAt fields 4 == normalWeight
                && builtins.elemAt fields 5 == "0"
                && (
                  !(builtins.elem count [
                    11
                    17
                  ])
                  || builtins.elem (builtins.elemAt fields (count - 1)) [
                    ""
                    "Regular"
                  ]
                );
            in
            fontMatches "Sarasa Term J" (fonts.fixed or "")
            && fontMatches "Sarasa Gothic J" (fonts.general or "");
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
              !(gtkRootImportsPalette (gtk3Root.text or "") && gtkRootImportsPalette (gtk4Root.text or ""))
            ) "gtk-root-css"
            ++ lib.optional (home.qt.style.package != null) "qt-style-package"
            ++ lib.optional (
              !(
                qtAppearanceValid "5" qt5
                && qtAppearanceValid "6" qt6
                && qtFontsValid 5 qt5Settings
                && qtFontsValid 6 qt6Settings
              )
            ) "qtct-appearance"
            ++ lib.optional (
              !(
                (homeEnvironment.QT_QPA_PLATFORMTHEME or null) == "qt5ct"
                && (homeEnvironment.QT_STYLE_OVERRIDE or null) == "Fusion"
                && (userEnvironment.QT_QPA_PLATFORMTHEME or null) == "qt5ct"
                && (userEnvironment.QT_STYLE_OVERRIDE or null) == "Fusion"
              )
            ) "qt-runtime-environment"
            ++ lib.optional (
              (portal."org.freedesktop.impl.portal.FileChooser" or null) != "luciole;gtk"
            ) "qt-filechooser-portal";
        in
        map (failure: "${name}:${failure}") failures
      ) workstationThemeTargets;
    in
    pkgs.runCommand "desktop-theme-contract" { } ''
      ${
        if desktopThemeFailures == [ ] then
          ""
        else
          throw "Desktop theme contracts failed: ${lib.concatStringsSep ", " desktopThemeFailures}"
      }

      touch "$out"
    '';

  theme-projection-contract =
    let
      themeTemplates = torvaldsHome.programs.noctalia.settings.theme.templates;
      noctaliaTemplateInputs = lib.unique (
        lib.concatMap (
          target:
          map (template: "${template.input_path}") (
            builtins.attrValues target.home.programs.noctalia.settings.theme.templates.user
          )
        ) workstationThemeTargets
      );
      applyReceiptTemplate = themeTemplates.user.nix_apply_receipt;
      torvaldsGtkApplyScript = "${torvaldsHome.programs.noctalia.package}/share/noctalia/assets/templates/gtk/apply.sh";
      niriStartupEntriesFor = home: home.wayland.windowManager.niri.settings.spawn-at-startup or [ ];
      communityThemeHelpers = builtins.filter (
        entry:
        entry != [ ] && builtins.match ".*apply-noctalia-community-themes.*" (builtins.head entry) != null
      ) (niriStartupEntriesFor torvaldsHome);
      communityThemeHelper =
        if builtins.length communityThemeHelpers == 1 then
          builtins.head (builtins.head communityThemeHelpers)
        else
          pkgs.writeShellScript "missing-apply-noctalia-community-themes" "exit 1";
      noctaliaRuntimeHelperClosure = pkgs.closureInfo {
        rootPaths = [
          communityThemeHelper
          applyReceiptTemplate.post_hook
        ];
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
          receiptTemplate = templates.user.nix_apply_receipt;
          receiptStagedPath = "${home.xdg.stateHome}/noctalia/theme-apply-receipt.json.next";
          templateIndexes = map (template: template.index) (builtins.attrValues templates.user);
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
          cacheInspectorProjection = home.xdg.configFile."nixconf/community-cache-ready.py" or { };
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
            assertion = templates.enable_community_templates && enabledConsumerIds == templates.community_ids;
          }
          {
            label = "${name}: community template runtime prerequisites";
            assertion = builtins.elem "jq" packageNames && builtins.elem "python3" packageNames;
          }
          {
            label = "${name}: Noctalia community helper startup";
            assertion = builtins.length helpers == 1;
          }
          {
            label = "${name}: active Noctalia cache inspector";
            assertion =
              (cacheInspectorProjection.enable or false) && (cacheInspectorProjection.source or null) != null;
          }
          {
            label = "${name}: Noctalia apply completion receipt";
            assertion =
              receiptTemplate.enabled
              && receiptTemplate.index == lib.foldl' lib.max 0 templateIndexes
              && builtins.length (builtins.filter (index: index == receiptTemplate.index) templateIndexes) == 1
              && receiptTemplate.output_path == receiptStagedPath
              && (receiptTemplate.post_hook or "") != "";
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
    pkgs.runCommand "theme-projection-contract"
      {
        THEME_RECEIPT_HOOK = applyReceiptTemplate.post_hook;
        THEME_COMMUNITY_INSPECTOR = communityCacheInspector;
        THEME_RUNTIME_SCRIPT = ../home/desktop/theme/theme-runtime.py;
        THEME_ADW_SHARE = "${pkgs.adw-gtk3}/share";
        THEME_RUNTIME_SHELL = pkgs.runtimeShell;
      }
      ''
        ${
          if failedThemeContracts == [ ] then
            ""
          else
            throw "Theme projection contracts failed: ${lib.concatStringsSep ", " failedThemeContracts}"
        }

        for template in ${lib.escapeShellArgs (noctaliaTemplateInputs ++ [ torvaldsGtkApplyScript ])}; do
          if ! test -s "$template"; then
            echo "Noctalia template is missing or empty: $template" >&2
            exit 1
          fi
        done

        runtime_helper_closure=${lib.escapeShellArg "${noctaliaRuntimeHelperClosure}/store-paths"}
        verify_runtime_helper() {
          candidate="$1"
          label="$2"
          runtime_paths="$TMPDIR/$label-runtime-paths"

          if ! test -x "$candidate"; then
            echo "$label is not an executable runtime helper: $candidate" >&2
            return 1
          fi

          ${pkgs.gnugrep}/bin/grep -Eo \
            '/nix/store/[0-9a-z]{32}-[-A-Za-z0-9._+/@=,]+' \
            "$candidate" \
            | ${lib.getExe' pkgs.coreutils "sort"} -u > "$runtime_paths"

          while IFS= read -r runtime_path; do
            runtime_root="$(${lib.getExe' pkgs.coreutils "printf"} '%s\n' "$runtime_path" \
              | ${lib.getExe' pkgs.coreutils "cut"} -d/ -f1-4)"
            case "$runtime_root" in
              /nix/store/*-source)
                echo "$label leaks a source-tree runtime path: $runtime_path" >&2
                return 1
                ;;
            esac
            if ! test -e "$runtime_path"; then
              echo "$label references a missing runtime path: $runtime_path" >&2
              return 1
            fi
            if ! ${pkgs.gnugrep}/bin/grep -Fxq -- "$runtime_root" "$runtime_helper_closure"; then
              echo "$label references a path outside its runtime closure: $runtime_path" >&2
              return 1
            fi
          done < "$runtime_paths"
        }

        for gtk_theme in adw-gtk3 adw-gtk3-dark; do
          if ! test -d ${lib.escapeShellArg "${pkgs.adw-gtk3}/share/themes"}/"$gtk_theme"; then
            echo "adw-gtk3 package is missing the contracted theme: $gtk_theme" >&2
            exit 1
          fi
        done

        verify_runtime_helper ${lib.escapeShellArg communityThemeHelper} "community-theme-helper"
        verify_runtime_helper ${lib.escapeShellArg applyReceiptTemplate.post_hook} "theme-receipt-hook"

        ${lib.getExe pkgs.python3} ${./theme-test.py} runtime

        touch "$out"
      '';

  community-cache-contract =
    pkgs.runCommand "community-cache-contract"
      {
        THEME_COMMUNITY_INSPECTOR = communityCacheInspector;
      }
      ''
        ${lib.getExe pkgs.python3} ${./theme-test.py} cache
        touch "$out"
      '';
}
