{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
}:
let
  neumannHome = neumann.config.hjem.users.jungblee;
  torvaldsHome = torvalds.config.hjem.users.jungblee;
  turingHome = turing.config.hjem.users.jungblee;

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
      torvaldsGtk3RootText = (torvaldsHome.xdg.config.files."gtk-3.0/gtk.css" or { }).text or "";
      torvaldsQt5Text = (torvaldsHome.xdg.config.files."qt5ct/qt5ct.conf" or { }).text or "";
      torvaldsQt6Text = (torvaldsHome.xdg.config.files."qt6ct/qt6ct.conf" or { }).text or "";
      desktopThemeFailures = lib.concatMap (
        target:
        let
          inherit (target) name home system;
          dconfDbs = system.config.programs.dconf.profiles.user.databases or [ ];
          dconfInterface = lib.foldl' (
            acc: db: acc // (db.settings."org/gnome/desktop/interface" or { })
          ) { } dconfDbs;
          dconfLocks = lib.concatMap (db: db.locks or [ ]) dconfDbs;
          dconfLockAll = lib.any (db: db.lockAll or false) dconfDbs;
          qt5Text = (home.xdg.config.files."qt5ct/qt5ct.conf" or { }).text or "";
          qt6Text = (home.xdg.config.files."qt6ct/qt6ct.conf" or { }).text or "";
          homeEnvironment = home.environment.sessionVariables;
          envDText = (home.xdg.config.files."environment.d/10-hjem.conf" or { }).text or "";
          gtkThemeEnvironments = [
            system.config.environment.variables
            system.config.environment.sessionVariables
            system.config.systemd.globalEnvironment
            homeEnvironment
            (home.programs.niri.environment or { })
          ];
          gtk3RootText = (home.xdg.config.files."gtk-3.0/gtk.css" or { }).text or "";
          gtk4RootText = (home.xdg.config.files."gtk-4.0/gtk.css" or { }).text or "";
          gtk3IniText = (home.xdg.config.files."gtk-3.0/settings.ini" or { }).text or "";
          gtk4IniText = (home.xdg.config.files."gtk-4.0/settings.ini" or { }).text or "";
          failures =
            lib.optional (home.files ? ".gtkrc-2.0") "gtk2-enabled"
            ++ lib.optional (!system.config.programs.dconf.enable) "gtk-dconf-runtime"
            ++ lib.optional (
              !(
                !(builtins.hasAttr "gtk-theme" dconfInterface)
                && !(builtins.hasAttr "color-scheme" dconfInterface)
                && dconfLocks == [ ]
                && !dconfLockAll
                && !(lib.hasInfix "gtk-theme-name" gtk3IniText)
                && !(lib.hasInfix "gtk-theme-name" gtk4IniText)
                && !(lib.hasInfix "gtk-application-prefer-dark-theme" gtk3IniText)
                && !(lib.hasInfix "gtk-application-prefer-dark-theme" gtk4IniText)
              )
            ) "gtk-runtime-owner"
            ++ lib.optional (lib.any (
              environment: builtins.hasAttr "GTK_THEME" environment
            ) gtkThemeEnvironments) "gtk-global-override"
            ++ lib.optional (!hasExactPackage pkgs.adw-gtk3 home.packages) "adw-gtk3-package"
            ++ lib.optional (!hasExactPackage pkgs.glib home.packages) "gsettings-package"
            ++ lib.optional (
              !(
                lib.hasInfix ''@import url("noctalia.css");'' torvaldsGtk3RootText
                && gtk3RootText == torvaldsGtk3RootText
                && gtk4RootText == gtk3RootText
              )
            ) "gtk-root-css"
            ++ lib.optional (
              !(
                system.config.qt.enable
                && system.config.qt.platformTheme == "qt5ct"
                && system.config.qt.style == null
              )
            ) "qt-system-module"
            ++ lib.optional (
              !(
                torvaldsQt5Text != ""
                && torvaldsQt6Text != ""
                && qt5Text == torvaldsQt5Text
                && qt6Text == torvaldsQt6Text
                && lib.hasInfix "style=Fusion" qt5Text
                && lib.hasInfix "style=Fusion" qt6Text
                && lib.hasInfix ",400," qt6Text
              )
            ) "qtct-appearance"
            ++ lib.optional (
              !(
                (homeEnvironment.QT_QPA_PLATFORMTHEME or null) == "qt5ct"
                && (homeEnvironment.QT_STYLE_OVERRIDE or null) == "Fusion"
                && lib.hasInfix ''QT_QPA_PLATFORMTHEME="qt5ct"'' envDText
                && lib.hasInfix ''QT_STYLE_OVERRIDE="Fusion"'' envDText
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
      validatedNoctaliaConfig = torvaldsHome.xdg.config.files."noctalia/config.toml".source;
      niriStartupEntriesFor = home: home.programs.niri.spawnAtStartup or [ ];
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
          noctaliaUserServices = home.systemd.services or { };
          templates = home.programs.noctalia.settings.theme.templates;
          gtkApplyTemplate = templates.user.nix_gtk_apply or { };
          gtk3Index = templates.user.nix_gtk3.index or 0;
          gtk4Index = templates.user.nix_gtk4.index or 0;
          packageNames = map (package: package.pname or (lib.getName package)) home.packages;
          consumers = {
            bat = builtins.elem "bat" packageNames;
            discord = builtins.elem "vesktop" packageNames;
            fastfetch = builtins.elem "fastfetch-unwrapped" packageNames;
            lazygit = builtins.elem "lazygit" packageNames;
            obsidian = builtins.elem "obsidian" packageNames;
            yazi = builtins.elem "yazi" packageNames;
            zed = builtins.any (p: lib.hasPrefix "zed-editor" p) packageNames;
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
            assertion = (home.xdg.config.files."vesktop/settings.json".clobber or false);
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

          # Verify Vencord enables the Noctalia theme on every workstation without IFD.
          for vencord_cfg in ${
            lib.escapeShellArgs (
              map (
                target: "${target.home.xdg.config.files."vesktop/settings/settings.json".source}"
              ) workstationThemeTargets
            )
          }; do
            ${lib.getExe pkgs.jq} -e '.enabledThemes == ["noctalia.theme.css"]' "$vencord_cfg" >/dev/null
          done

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
