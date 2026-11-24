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
  hasExactPackage =
    expected: packages: lib.any (candidate: (candidate.outPath or null) == expected.outPath) packages;

  communityCacheInspectorSource = ../home/desktop/theme/community-cache-ready.py;
  communityCacheInspector = pkgs.writeText "community-cache-ready.py" (
    builtins.readFile communityCacheInspectorSource
  );
  communityManifestText = ''
    [catalog.fixture]
    name = "Fixture"
    category = "test"

    [templates.fixture]
    input_path = "theme.css"
    output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
    post_hook = "bash '{{ config_dir }}/apply.sh'"
  '';
  communityThemeText = ":root { --fixture: {{ colors.primary.default.hex }}; }\n";
  communityHookText = "#!/bin/sh\nexit 0\n";
  communityManifestFixture = pkgs.writeText "community-template.toml" communityManifestText;
  communityUncataloguedManifestText = ''
    [catalog.fixture]
    name = "Fixture"
    category = "test"

    [templates.fixture]
    input_path = "theme.css"
    output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
    post_hook = "bash '{{ config_dir }}/uncatalogued.sh'"
  '';
  communityUncataloguedManifestFixture = pkgs.writeText "community-uncatalogued-template.toml" communityUncataloguedManifestText;
  communityThemeFixture = pkgs.writeText "community-theme.css" communityThemeText;
  communityHookFixture = pkgs.writeText "community-apply.sh" communityHookText;
  communityFiles = [
    {
      name = "template.toml";
      md5 = builtins.hashString "md5" communityManifestText;
    }
    {
      name = "theme.css";
      md5 = builtins.hashString "md5" communityThemeText;
    }
    {
      name = "apply.sh";
      md5 = builtins.hashString "md5" communityHookText;
    }
  ];
  communityCatalogFixture = pkgs.writeText "community-catalog.json" (
    builtins.toJSON [
      {
        name = "fixture";
        files = communityFiles;
      }
    ]
  );
  communityMetadataFixture = pkgs.writeText "community-metadata.json" (
    builtins.toJSON {
      files = builtins.listToAttrs (
        map (file: {
          inherit (file) name;
          value = file.md5;
        }) communityFiles
      );
    }
  );
  communityUncataloguedFiles = map (
    file:
    if file.name == "template.toml" then
      file // { md5 = builtins.hashString "md5" communityUncataloguedManifestText; }
    else
      file
  ) communityFiles;
  communityUncataloguedCatalogFixture = pkgs.writeText "community-uncatalogued-catalog.json" (
    builtins.toJSON [
      {
        name = "fixture";
        files = communityUncataloguedFiles;
      }
    ]
  );
  communityUncataloguedMetadataFixture = pkgs.writeText "community-uncatalogued-metadata.json" (
    builtins.toJSON {
      files = builtins.listToAttrs (
        map (file: {
          inherit (file) name;
          value = file.md5;
        }) communityUncataloguedFiles
      );
    }
  );
  communityInlineCatalogFixture = pkgs.writeText "community-inline-catalog.json" (
    builtins.toJSON [
      {
        name = "fixture";
        files = communityFiles;
        templates.fixture = {
          input_path = "theme.css";
          output_path = "$XDG_CONFIG_HOME/fixture/theme.css";
        };
      }
    ]
  );

  expectedCommunityThemeIds = [
    "bat"
    "discord"
    "fastfetch"
    "lazygit"
    "obsidian"
    "yazi"
    "zed"
    "zen-browser"
  ];
  expectedPinnedThemeIds = [
    "nix_apply_receipt"
    "nix_btop"
    "nix_ghostty"
    "nix_gtk3"
    "nix_gtk4"
    "nix_helix"
    "nix_niri"
    "nix_qt"
    "nix_starship"
  ];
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
  applyReceiptFinalPath = "${torvaldsHome.xdg.stateHome}/noctalia/theme-apply-receipt.json";
  applyReceiptStagedPath = "${applyReceiptFinalPath}.next";
  themeBootstrapStatusPath = "${torvaldsHome.xdg.stateHome}/noctalia/theme-bootstrap-status.json";
  userTemplateIndexes = map (template: template.index) (builtins.attrValues themeTemplates.user);
  installedPackageNames = map (
    package: package.pname or package.name or ""
  ) torvaldsHome.home.packages;
  themeConsumers = {
    bat = torvaldsHome.programs.bat.enable;
    discord = torvaldsHome.programs.vesktop.enable;
    fastfetch = torvaldsHome.programs.fastfetch.enable;
    lazygit = torvaldsHome.programs.lazygit.enable;
    obsidian = torvaldsHome.programs.obsidian.enable;
    yazi = torvaldsHome.programs.yazi.enable;
    zed = torvaldsHome.programs.zed-editor.enable;
    zen-browser = builtins.elem "zen-browser" installedPackageNames;
  };
  enabledThemeConsumerIds = builtins.attrNames (lib.filterAttrs (_: enabled: enabled) themeConsumers);
  expectedZedThemeSelector = {
    mode = "system";
    dark = "Noctalia Dark";
    light = "Noctalia Light";
  };
  zedThemeSelector = torvaldsHome.programs.zed-editor.userSettings.theme or { };
  normalizeHomeFileTarget =
    target:
    let
      absolute =
        if lib.hasPrefix "/" target then target else "${torvaldsHome.home.homeDirectory}/${target}";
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
      builtins.attrValues torvaldsHome.home.file
    );
  batRoot = "${torvaldsHome.home.homeDirectory}/.config/bat/config";
  fastfetchRoot = "${torvaldsHome.home.homeDirectory}/.config/fastfetch/config.jsonc";
  lazygitRoot = "${torvaldsHome.home.homeDirectory}/.config/lazygit/config.yml";
  yaziRoot = "${torvaldsHome.home.homeDirectory}/.config/yazi/theme.toml";
  niriStartupEntriesFor = home: home.wayland.windowManager.niri.settings.spawn-at-startup or [ ];
  workstationNoctaliaStartupFailures = lib.concatMap (
    target:
    let
      inherit (target) name home;
      entries = niriStartupEntriesFor home;
      noctalia = lib.getExe home.programs.noctalia.package;
      noctaliaEntries = builtins.filter (entry: entry != [ ] && builtins.head entry == noctalia) entries;
      directForegroundEntries = builtins.filter (entry: entry == [ noctalia ]) entries;
      noctaliaUserServices = home.systemd.user.services or { };
    in
    lib.optional (!(home.programs.noctalia.enable or false)) "${name}:noctalia-disabled"
    ++ lib.optional (
      (home.programs.noctalia.systemd.enable or false) || builtins.hasAttr "noctalia" noctaliaUserServices
    ) "${name}:noctalia-systemd-owner"
    ++ lib.optional (home.programs.noctalia.settings.shell.launch_apps_as_systemd_services or false
    ) "${name}:noctalia-systemd-app-launch"
    ++ lib.optional (
      builtins.length directForegroundEntries != 1 || builtins.length noctaliaEntries != 1
    ) "${name}:noctalia-foreground-startup"
  ) workstationThemeTargets;
  torvaldsNiriStartupEntries = niriStartupEntriesFor torvaldsHome;
  communityThemeHelpers = builtins.filter (
    entry:
    entry != [ ] && builtins.match ".*apply-noctalia-community-themes.*" (builtins.head entry) != null
  ) torvaldsNiriStartupEntries;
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
  activeCacheInspectorProjection =
    torvaldsHome.xdg.configFile."nixconf/community-cache-ready.py" or { };
  themeContractResults = [
    {
      label = "community template inventory";
      assertion =
        themeTemplates.enable_community_templates
        && themeTemplates.community_ids == expectedCommunityThemeIds;
    }
    {
      label = "community template consumers";
      assertion = enabledThemeConsumerIds == expectedCommunityThemeIds;
    }
    {
      label = "community template runtime prerequisites";
      assertion =
        builtins.elem "jq" installedPackageNames && builtins.elem "python3" installedPackageNames;
    }
    {
      label = "Noctalia community helper startup";
      assertion = builtins.length communityThemeHelpers == 1;
    }
    {
      label = "active Noctalia cache inspector";
      assertion =
        (activeCacheInspectorProjection.enable or false)
        && toString (activeCacheInspectorProjection.source or null) == toString communityCacheInspector;
    }
    {
      label = "Noctalia apply completion receipt";
      assertion =
        applyReceiptTemplate.enabled
        && applyReceiptTemplate.index == lib.foldl' lib.max 0 userTemplateIndexes
        &&
          builtins.length (builtins.filter (index: index == applyReceiptTemplate.index) userTemplateIndexes)
          == 1
        && applyReceiptTemplate.output_path == applyReceiptStagedPath
        && builtins.match ".*publish-noctalia-theme-apply-receipt.*" applyReceiptTemplate.post_hook != null;
    }
    {
      label = "pinned template inventory";
      assertion =
        !themeTemplates.enable_builtin_templates
        && themeTemplates.builtin_ids == [ ]
        && builtins.attrNames themeTemplates.user == expectedPinnedThemeIds;
    }
    {
      label = "Vesktop theme writer and selector";
      assertion =
        !(builtins.hasAttr "nix_vesktop" themeTemplates.user)
        && !torvaldsHome.stylix.targets.vesktop.enable
        && torvaldsHome.programs.vesktop.vencord.settings.enabledThemes == [ "noctalia.theme.css" ];
    }
    {
      label = "Zed dynamic theme selector";
      assertion = zedThemeSelector == expectedZedThemeSelector;
    }
    # These community hooks mutate their consumer roots. Keeping the matching
    # Home Manager projections empty leaves each root with a single writer.
    {
      label = "Bat theme writer exclusivity";
      assertion =
        torvaldsHome.programs.bat.config == { }
        && !torvaldsHome.programs.ghostty.installBatSyntax
        && !homeFileOverlaps batRoot;
    }
    {
      label = "Fastfetch theme writer exclusivity";
      assertion = torvaldsHome.programs.fastfetch.settings == { } && !homeFileOverlaps fastfetchRoot;
    }
    {
      label = "Lazygit theme writer exclusivity";
      # The HM module retains a disabled file node even with empty settings;
      # verify the activation graph, not only the input option.
      assertion = torvaldsHome.programs.lazygit.settings == { } && !homeFileOverlaps lazygitRoot;
    }
    {
      label = "Yazi theme writer exclusivity";
      assertion = torvaldsHome.programs.yazi.theme == { } && !homeFileOverlaps yaziRoot;
    }
  ];
  failedThemeContracts =
    map (entry: entry.label) (builtins.filter (entry: !entry.assertion) themeContractResults)
    ++ workstationNoctaliaStartupFailures;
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
      systemEnvironment = system.config.environment.variables;
      systemSessionEnvironment = system.config.environment.sessionVariables;
      systemdGlobalEnvironment = system.config.systemd.globalEnvironment;
      niriEnvironment = home.wayland.windowManager.niri.settings.environment or { };
      gtkThemeEnvironments = [
        systemEnvironment
        systemSessionEnvironment
        systemdGlobalEnvironment
        homeEnvironment
        userEnvironment
        niriEnvironment
      ];
      kvantumStylePackages = [
        pkgs.libsForQt5.qtstyleplugin-kvantum
        pkgs.qt6Packages.qtstyleplugin-kvantum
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
        ++ lib.optional (
          !(
            (interface."font-name" or null) == "Sarasa Gothic J 12"
            && (interface."icon-theme" or null) == "WhiteSur"
            && (interface."cursor-theme" or null) == "Maple"
            && (interface."cursor-size" or null) == 64
          )
        ) "gtk-stable-gsettings"
        ++ lib.optional (lib.any (
          environment: builtins.hasAttr "GTK_THEME" environment
        ) gtkThemeEnvironments) "gtk-global-override"
        ++ lib.optional (!hasExactPackage pkgs.adw-gtk3 home.home.packages) "adw-gtk3-package"
        ++ lib.optional (!hasExactPackage pkgs.glib home.home.packages) "gsettings-package"
        ++ lib.optional (
          !(gtkRootImportsPalette (gtk3Root.text or "") && gtkRootImportsPalette (gtk4Root.text or ""))
        ) "gtk-root-css"
        ++ lib.optional (
          !(
            home.qt.enable
            && home.qt.platformTheme.name == "qtct"
            && home.qt.style.name == "Fusion"
            && home.qt.style.package == null
            && !home.qt.kvantum.enable
            && !home.stylix.targets.qt.enable
            && !(lib.any (package: hasExactPackage package home.home.packages) kvantumStylePackages)
            && !(lib.any (
              package: hasExactPackage package system.config.environment.systemPackages
            ) kvantumStylePackages)
          )
        ) "qt-fusion"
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
          (portal."org.freedesktop.impl.portal.FileChooser" or null) != "gtk"
        ) "qt-filechooser-portal";
    in
    map (failure: "${name}:${failure}") failures
  ) workstationThemeTargets;

in
{
  desktop-theme-contract = pkgs.runCommand "desktop-theme-contract" { } ''
    ${
      if desktopThemeFailures == [ ] then
        ""
      else
        throw "Desktop theme contracts failed: ${lib.concatStringsSep ", " desktopThemeFailures}"
    }

    touch "$out"
  '';

  theme-projection-contract = pkgs.runCommand "theme-projection-contract" { } ''
    ${
      if failedThemeContracts == [ ] then
        ""
      else
        throw "Theme projection contracts failed: ${lib.concatStringsSep ", " failedThemeContracts}"
    }

    for template in ${lib.escapeShellArgs noctaliaTemplateInputs}; do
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

    verify_gtk_runtime_hook() {
      receipt_hook="$1"
      set -- $(${pkgs.gnugrep}/bin/grep -Eo '/nix/store/[0-9a-z]+-sync-noctalia-gtk-appearance' "$receipt_hook" | ${lib.getExe' pkgs.coreutils "sort"} -u)
      if test "$#" -ne 1 || ! test -x "$1"; then
        echo "Noctalia receipt hook does not reference exactly one executable GTK runtime sync" >&2
        return 1
      fi
      gtk_sync="$1"
      ${pkgs.gnugrep}/bin/grep -Fq -- '/gtk/apply.sh' "$gtk_sync"
      ${pkgs.gnugrep}/bin/grep -Fq -- '"$mode"' "$gtk_sync"
      if ${pkgs.gnugrep}/bin/grep -Fq -- '--appearance-only' "$gtk_sync"; then
        echo "GTK runtime sync cannot suppress adw-gtk3 selection" >&2
        return 1
      fi
      verify_runtime_helper "$gtk_sync" "gtk-runtime-sync"
    }

    ${lib.concatMapStringsSep "\n" (
      target:
      "verify_gtk_runtime_hook ${lib.escapeShellArg target.home.programs.noctalia.settings.theme.templates.user.nix_apply_receipt.post_hook}"
    ) workstationThemeTargets}

    for gtk_theme in adw-gtk3 adw-gtk3-dark; do
      if ! test -d ${lib.escapeShellArg "${pkgs.adw-gtk3}/share/themes"}/"$gtk_theme"; then
        echo "adw-gtk3 package is missing the contracted theme: $gtk_theme" >&2
        exit 1
      fi
    done

    verify_runtime_helper ${lib.escapeShellArg communityThemeHelper} "community-theme-helper"
    verify_runtime_helper ${lib.escapeShellArg applyReceiptTemplate.post_hook} "theme-receipt-hook"

    receipt_hook=${lib.escapeShellArg applyReceiptTemplate.post_hook}
    for expected in \
      ${lib.escapeShellArg (toString communityCacheInspector)} \
      --frontier \
      ${lib.escapeShellArg applyReceiptStagedPath} \
      ${lib.escapeShellArg applyReceiptFinalPath} \
      ${lib.escapeShellArg themeBootstrapStatusPath} \
      ${lib.escapeShellArg ''${lib.getExe' pkgs.coreutils "mv"} -f -T -- "$publish" "$final"''}; do
      ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$receipt_hook"
    done

    touch "$out"
  '';

  community-cache-contract =
    pkgs.runCommand "community-cache-contract"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.python3
        ];
      }
      ''
            mkdir -p cache/fixture
            cp ${communityCatalogFixture} cache/catalog.json
            cp ${communityManifestFixture} cache/fixture/template.toml
            cp ${communityThemeFixture} cache/fixture/theme.css
            cp ${communityHookFixture} cache/fixture/apply.sh
            cp ${communityMetadataFixture} cache/fixture/.noctalia-cache.json

            python3 ${communityCacheInspector} --json cache fixture missing > report.json
            jq -e '
              (.version == 1)
              and (.selected_ids == ["fixture", "missing"])
          and (.current_ids == ["fixture"])
          and (.ids[0].observed and .ids[0].rerender_ready and .ids[0].current)
          and (.ids[0].content_fingerprint | test("^[0-9a-f]{64}$"))
          and ((.ids[1].observed | not) and (.ids[1].current | not))
        ' report.json >/dev/null
        python3 ${communityCacheInspector} --frontier cache fixture missing > frontier.txt
        grep -Eq '^fixture:[0-9a-f]{64}$' frontier.txt

            chmod u+w cache/fixture/theme.css
            printf '\n/* drift */\n' >> cache/fixture/theme.css
            python3 ${communityCacheInspector} --json cache fixture > drift.json
        jq -e '
              (.ids[0].observed and .ids[0].rerender_ready)
              and (.ids[0].metadata_current)
              and (.ids[0].bytes_current | not)
              and (.ids[0].current | not)
        ' drift.json >/dev/null
        test -z "$(python3 ${communityCacheInspector} --frontier cache fixture)"

            mkdir -p uncatalogued/fixture
            cp ${communityUncataloguedCatalogFixture} uncatalogued/catalog.json
            cp ${communityUncataloguedManifestFixture} uncatalogued/fixture/template.toml
            cp ${communityThemeFixture} uncatalogued/fixture/theme.css
            cp ${communityHookFixture} uncatalogued/fixture/apply.sh
            cp ${communityHookFixture} uncatalogued/fixture/uncatalogued.sh
            cp ${communityUncataloguedMetadataFixture} uncatalogued/fixture/.noctalia-cache.json
            python3 ${communityCacheInspector} --json uncatalogued fixture > uncatalogued.json
            jq -e '
              (.ids[0].rerender_ready | not)
              and (.ids[0].current | not)
              and (.ids[0].reason == "manifest_dependency_not_catalogued")
            ' uncatalogued.json >/dev/null

            mkdir -p inline/fixture
            cp ${communityInlineCatalogFixture} inline/catalog.json
            cp ${communityManifestFixture} inline/fixture/template.toml
            cp ${communityThemeFixture} inline/fixture/theme.css
            cp ${communityHookFixture} inline/fixture/apply.sh
            cp ${communityMetadataFixture} inline/fixture/.noctalia-cache.json
            python3 ${communityCacheInspector} --json inline fixture > inline.json
            jq -e '
              (.ids[0].current | not)
              and (.ids[0].reason == "inline_catalog_topology_unsupported")
            ' inline.json >/dev/null

            touch "$out"
      '';
}
