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
              (portal."org.freedesktop.impl.portal.FileChooser" or null) != "gtk"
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
      torvaldsStateHome = torvaldsHome.xdg.stateHome;
      torvaldsNoctaliaExe = lib.getExe torvaldsHome.programs.noctalia.package;
      torvaldsGtkApplyScript = "${torvaldsHome.programs.noctalia.package}/share/noctalia/assets/templates/gtk/apply.sh";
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
        lib.optional (
          (home.programs.noctalia.systemd.enable or false) || builtins.hasAttr "noctalia" noctaliaUserServices
        ) "${name}:noctalia-systemd-owner"
        ++ lib.optional (
          builtins.length directForegroundEntries != 1 || builtins.length noctaliaEntries != 1
        ) "${name}:noctalia-foreground-startup"
      ) workstationThemeTargets;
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
          ) (niriStartupEntriesFor home);
          cacheInspectorProjection = home.xdg.configFile."nixconf/community-cache-ready.py" or { };
        in
        [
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
      failedThemeContracts =
        map (entry: entry.label) (
          builtins.filter (entry: !entry.assertion) (
            lib.concatMap themeContractResultsFor workstationThemeTargets
          )
        )
        ++ workstationNoctaliaStartupFailures;
    in
    pkgs.runCommand "theme-projection-contract" { } ''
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

      ${lib.getExe pkgs.python3} - \
        ${lib.escapeShellArg applyReceiptTemplate.post_hook} \
        ${lib.escapeShellArg torvaldsStateHome} \
        ${lib.escapeShellArg torvaldsNoctaliaExe} \
        ${lib.escapeShellArg (toString communityCacheInspector)} \
        ${lib.escapeShellArg "${pkgs.adw-gtk3}/share"} \
        ${lib.escapeShellArg pkgs.runtimeShell} <<'PY'
      import hashlib
      import json
      import os
      import re
      import subprocess
      import sys
      import tempfile
      from pathlib import Path

      hook_src, old_state_home, old_noctalia, inspector_src, adw_share, runtime_shell = sys.argv[1:]
      inspector_sha256 = hashlib.sha256(Path(inspector_src).read_bytes()).hexdigest()

      with tempfile.TemporaryDirectory(prefix="theme-receipt-test-") as tmp:
          root = Path(tmp)
          state_home = root / "state"
          config_home = root / "config"
          noctalia_state = state_home / "noctalia"
          cache_dir = noctalia_state / "community-templates"
          bin_dir = root / "bin"
          for directory in (
              cache_dir,
              bin_dir,
              config_home / "gtk-3.0",
              config_home / "gtk-4.0",
          ):
              directory.mkdir(parents=True, mode=0o700)

          for gtk_dir in (config_home / "gtk-3.0", config_home / "gtk-4.0"):
              (gtk_dir / "gtk.css").write_text("", encoding="utf-8")
              (gtk_dir / "noctalia.css").write_text("/* palette */\n", encoding="utf-8")

          mode_log = root / "noctalia.log"
          stub_noctalia = bin_dir / "noctalia"
          stub_noctalia.write_text(
              f"#!{runtime_shell}\n"
              f"printf '%s\\n' \"$*\" >> {json.dumps(str(mode_log))}\n"
              "printf 'dark\\n'\n",
              encoding="utf-8",
          )
          os.chmod(stub_noctalia, 0o700)

          hook_text = Path(hook_src).read_text(encoding="utf-8").replace(old_state_home, str(state_home))
          for store_path in sorted(set(re.findall(r"/nix/store/[0-9a-z]{32}-[-A-Za-z0-9._+/@=,]+", hook_text))):
              candidate = Path(store_path)
              if not candidate.is_file() or not os.access(candidate, os.X_OK):
                  continue
              try:
                  content = candidate.read_text(encoding="utf-8")
              except UnicodeDecodeError:
                  continue
              if old_noctalia in content:
                  patched = bin_dir / f"patched-{candidate.name}"
                  patched.write_text(
                      content.replace(old_noctalia, str(stub_noctalia)),
                      encoding="utf-8",
                  )
                  os.chmod(patched, 0o700)
                  hook_text = hook_text.replace(store_path, str(patched))

          hook_text = hook_text.replace(old_noctalia, str(stub_noctalia))
          harness = bin_dir / "receipt-hook"
          harness.write_text(hook_text, encoding="utf-8")
          os.chmod(harness, 0o700)

          staged = noctalia_state / "theme-apply-receipt.json.next"
          final = noctalia_state / "theme-apply-receipt.json"
          status = noctalia_state / "theme-bootstrap-status.json"
          staged.write_text(
              json.dumps({
                  "schema": 1,
                  "mode": "dark",
                  "palette": {
                      "primary": "#112233",
                      "on_primary": "#223344",
                      "background": "#334455",
                      "on_background": "#445566",
                      "surface": "#556677",
                      "on_surface": "#667788",
                      "error": "#778899",
                  },
              }),
              encoding="utf-8",
          )
          status.write_text(
              json.dumps({
                  "schema": 1,
                  "inspector_sha256": inspector_sha256,
                  "receipt_sha256": "0" * 64,
                  "frontier": [],
              }),
              encoding="utf-8",
          )

          env = os.environ.copy()
          env["XDG_CONFIG_HOME"] = str(config_home)
          env["XDG_STATE_HOME"] = str(state_home)
          env["XDG_DATA_DIRS"] = adw_share
          env["GSETTINGS_BACKEND"] = "memory"
          subprocess.run([str(harness)], check=True, env=env)

          assert not staged.exists(), "staged receipt file was not removed"
          published = json.loads(final.read_text(encoding="utf-8"))
          assert published["schema"] == 1 and published["mode"] == "dark"
          assert published["inspector_sha256"] == inspector_sha256
          assert published["frontier"] == []

          expected_receipt_sha = hashlib.sha256(final.read_bytes()).hexdigest()
          updated_status = json.loads(status.read_text(encoding="utf-8"))
          assert updated_status["receipt_sha256"] == expected_receipt_sha

          assert "msg theme-mode-get" in mode_log.read_text(encoding="utf-8").splitlines()
          for css in (config_home / "gtk-3.0" / "gtk.css", config_home / "gtk-4.0" / "gtk.css"):
              assert '@import url("noctalia.css");' in css.read_text(encoding="utf-8")
      PY

      touch "$out"
    '';

  community-cache-contract =
    let
      themeText = ":root { --fixture: {{ colors.primary.default.hex }}; }\n";
      hookText = "#!/bin/sh\nexit 0\n";
      themeFixture = pkgs.writeText "community-theme.css" themeText;
      hookFixture = pkgs.writeText "community-apply.sh" hookText;
      mkCacheFixture =
        prefix: manifestText: extraCatalogFields:
        let
          files = [
            {
              name = "template.toml";
              md5 = builtins.hashString "md5" manifestText;
            }
            {
              name = "theme.css";
              md5 = builtins.hashString "md5" themeText;
            }
            {
              name = "apply.sh";
              md5 = builtins.hashString "md5" hookText;
            }
          ];
        in
        {
          manifest = pkgs.writeText "community-${prefix}-template.toml" manifestText;
          catalog = pkgs.writeText "community-${prefix}-catalog.json" (
            builtins.toJSON [
              (
                {
                  name = "fixture";
                  inherit files;
                }
                // extraCatalogFields
              )
            ]
          );
          metadata = pkgs.writeText "community-${prefix}-metadata.json" (
            builtins.toJSON {
              files = builtins.listToAttrs (
                map (file: {
                  inherit (file) name;
                  value = file.md5;
                }) files
              );
            }
          );
        };
      validCase = mkCacheFixture "valid" ''
        [catalog.fixture]
        name = "Fixture"
        category = "test"

        [templates.fixture]
        input_path = "theme.css"
        output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
        post_hook = "bash '{{ config_dir }}/apply.sh'"
      '' { };
      uncataloguedHookCase =
        let
          manifestText = ''
            [catalog.fixture]
            name = "Fixture"
            category = "test"

            [templates.fixture]
            input_path = "theme.css"
            output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
            post_hook = "bash '{{ config_dir }}/uncatalogued.sh'"
          '';
        in
        mkCacheFixture "uncatalogued" manifestText { };
      inlineCatalogCase =
        mkCacheFixture "inline"
          ''
            [catalog.fixture]
            name = "Fixture"
            category = "test"

            [templates.fixture]
            input_path = "theme.css"
            output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
            post_hook = "bash '{{ config_dir }}/apply.sh'"
          ''
          {
            templates.fixture = {
              input_path = "theme.css";
              output_path = "$XDG_CONFIG_HOME/fixture/theme.css";
            };
          };
      corruptTomlCase = mkCacheFixture "corrupt-toml" "not valid toml [" { };
      traversalCase = mkCacheFixture "traversal" ''
        [catalog.fixture]
        name = "Fixture"
        category = "test"

        [templates.fixture]
        input_path = "../evil"
        output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
      '' { };
      malformedModesCase = mkCacheFixture "malformed-modes" ''
        [catalog.fixture]
        name = "Fixture"
        category = "test"

        [templates.fixture]
        input_path = "theme.css"
        input_path_modes = { dark = "theme.css" }
        output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
      '' { };
      unparsedConfigDirCase = mkCacheFixture "unparsed-config-dir" ''
        [catalog.fixture]
        name = "Fixture"
        category = "test"

        [templates.fixture]
        input_path = "theme.css"
        output_path = "$XDG_CONFIG_HOME/fixture/theme.css"
        post_hook = "bash '{{ config_dir }}/apply.sh' && echo '{{ config_dir }}/$var'"
      '' { };
    in
    pkgs.runCommand "community-cache-contract"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.python3
        ];
      }
      ''
        populate_case() {
          dir="$1"
          catalog="$2"
          manifest="$3"
          metadata="$4"
          mkdir -p "$dir/fixture"
          cp "$catalog" "$dir/catalog.json"
          cp "$manifest" "$dir/fixture/template.toml"
          cp ${themeFixture} "$dir/fixture/theme.css"
          cp ${hookFixture} "$dir/fixture/apply.sh"
          cp "$metadata" "$dir/fixture/.noctalia-cache.json"
        }

        populate_case cache ${validCase.catalog} ${validCase.manifest} ${validCase.metadata}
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

        populate_case uncatalogued ${uncataloguedHookCase.catalog} ${uncataloguedHookCase.manifest} ${uncataloguedHookCase.metadata}
        cp ${hookFixture} uncatalogued/fixture/uncatalogued.sh
        python3 ${communityCacheInspector} --json uncatalogued fixture > uncatalogued.json
        jq -e '
          (.ids[0].rerender_ready | not)
          and (.ids[0].current | not)
          and (.ids[0].reason == "manifest_dependency_not_catalogued")
        ' uncatalogued.json >/dev/null

        populate_case inline ${inlineCatalogCase.catalog} ${inlineCatalogCase.manifest} ${inlineCatalogCase.metadata}
        python3 ${communityCacheInspector} --json inline fixture > inline.json
        jq -e '
          (.ids[0].current | not)
          and (.ids[0].reason == "inline_catalog_topology_unsupported")
        ' inline.json >/dev/null

        for invalid_spec in \
          "corrupt-toml ${corruptTomlCase.catalog} ${corruptTomlCase.manifest} ${corruptTomlCase.metadata}" \
          "traversal ${traversalCase.catalog} ${traversalCase.manifest} ${traversalCase.metadata}" \
          "malformed-modes ${malformedModesCase.catalog} ${malformedModesCase.manifest} ${malformedModesCase.metadata}" \
          "unparsed-config-dir ${unparsedConfigDirCase.catalog} ${unparsedConfigDirCase.manifest} ${unparsedConfigDirCase.metadata}"
        do
          set -- $invalid_spec
          case_name="$1"
          populate_case "$case_name" "$2" "$3" "$4"
          python3 ${communityCacheInspector} --json "$case_name" fixture > "$case_name.json"
          jq -e '
            (.ids[0].rerender_ready | not)
            and (.ids[0].current | not)
            and (.ids[0].reason == "manifest_invalid")
          ' "$case_name.json" >/dev/null
        done

        touch "$out"
      '';
}
