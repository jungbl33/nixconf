{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  zedSettings = builtins.fromJSON (builtins.readFile ../.zed/settings.json);
  helixLanguages = builtins.fromTOML (builtins.readFile ../.helix/languages.toml);

  orionHome = orion.config.home-manager.users.jungblee;
  neumannHome = neumann.config.home-manager.users.jungblee;
  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  turingHome = turing.config.home-manager.users.jungblee;

  workstationClientPackages =
    home:
    lib.filter (
      package:
      builtins.elem (lib.getName package) [
        "grok-bot"
        "moonlight-qt"
      ]
      || (lib.getName package == "t3code" && (package.outputName or "out") == "desktop")
    ) home.home.packages;
  referenceWorkstationClients = workstationClientPackages torvaldsHome;
  workstationClientPaths = packages: lib.sort builtins.lessThan (map (p: p.outPath) packages);
  workstationClientsAgree =
    lib.sort builtins.lessThan (map lib.getName referenceWorkstationClients) == [
      "grok-bot"
      "moonlight-qt"
      "t3code"
    ]
    &&
      lib.all
        (
          home:
          workstationClientPaths (workstationClientPackages home)
          == workstationClientPaths referenceWorkstationClients
          &&
            (home.xdg.mimeApps.defaultApplications."x-scheme-handler/grokbot" or [ ]) == [ "grok-bot.desktop" ]
          && (home.xdg.mimeApps.defaultApplications."x-scheme-handler/sand" or [ ]) == [ "grok-bot.desktop" ]
        )
        [
          neumannHome
          torvaldsHome
          turingHome
        ];

  desktopMatrixName = "desktop-matrix";
  hasTorvaldsDesktopMatrix = builtins.hasAttr desktopMatrixName torvalds.config.specialisation;
  torvaldsDesktopMatrixEntry =
    if hasTorvaldsDesktopMatrix then
      torvalds.config.specialisation.${desktopMatrixName}
    else
      throw "Torvalds is missing the desktop-matrix specialisation.";
  torvaldsDesktopMatrix = torvaldsDesktopMatrixEntry.configuration;
  desktopMatrixHome = torvaldsDesktopMatrix.home-manager.users.jungblee;
  desktopMatrixSessionIds = [
    "niri-noctalia"
    "niri-dms"
    "hyprland-noctalia"
    "hyprland-dms"
  ];
  desktopMatrixSessionPackages = torvaldsDesktopMatrix.services.displayManager.sessionPackages;
  desktopMatrixSessionPackage =
    if builtins.length desktopMatrixSessionPackages == 1 then
      builtins.head desktopMatrixSessionPackages
    else
      throw "The desktop matrix must own exactly one aggregate session package.";
  desktopMatrixSessionMetadata = desktopMatrixSessionPackage.sessionMetadata or { };
  desktopMatrixNiriSession = lib.getExe' torvaldsDesktopMatrix.programs.niri.package "niri-session";
  desktopMatrixHyprlandSession = lib.getExe' torvaldsDesktopMatrix.programs.hyprland.package "start-hyprland";
  expectedDesktopMatrixSessions = {
    niri-noctalia = {
      name = "Niri + Noctalia";
      compositor = "niri";
      desktopNames = "niri";
      shell = "noctalia";
      command = desktopMatrixNiriSession;
    };
    niri-dms = {
      name = "Niri + DMS";
      compositor = "niri";
      desktopNames = "niri";
      shell = "dms";
      command = desktopMatrixNiriSession;
    };
    hyprland-noctalia = {
      name = "Hyprland + Noctalia";
      compositor = "hyprland";
      desktopNames = "Hyprland";
      shell = "noctalia";
      command = desktopMatrixHyprlandSession;
    };
    hyprland-dms = {
      name = "Hyprland + DMS";
      compositor = "hyprland";
      desktopNames = "Hyprland";
      shell = "dms";
      command = desktopMatrixHyprlandSession;
    };
  };
  desktopMatrixMetadataFailures = lib.concatMap (
    id:
    let
      expected = expectedDesktopMatrixSessions.${id};
      actual = desktopMatrixSessionMetadata.${id} or { };
      launcher = toString (actual.launcher or "");
      expectedLauncherScript = ''
        set -eu

        export NIXCONF_DESKTOP_SHELL=${expected.shell}
        exec ${expected.command}
      '';
      expectedDesktopEntry = ''
        [Desktop Entry]
        Name=${expected.name}
        Comment=Torvalds experimental ${expected.compositor} session with ${expected.shell}
        Exec=${launcher}
        TryExec=${launcher}
        Type=Application
        DesktopNames=${expected.desktopNames};
      '';
      failures =
        lib.optional ((actual.name or null) != expected.name) "visible-name"
        ++ lib.optional ((actual.compositor or null) != expected.compositor) "compositor"
        ++ lib.optional ((actual.desktopNames or null) != expected.desktopNames) "desktop-names"
        ++ lib.optional ((actual.shell or null) != expected.shell) "shell"
        ++ lib.optional ((actual.launcherScript or null) != expectedLauncherScript) "launcher-script"
        ++ lib.optional ((actual.desktopEntry or null) != expectedDesktopEntry) "desktop-entry";
    in
    map (failure: "${id}:${failure}") failures
  ) desktopMatrixSessionIds;

  desktopMatrixNiriStartup =
    desktopMatrixHome.wayland.windowManager.niri.settings.spawn-at-startup or [ ];
  desktopMatrixNiriusd = "${pkgs.nirius}/bin/niriusd";
  desktopMatrixNoctalia = lib.getExe desktopMatrixHome.programs.noctalia.package;
  desktopMatrixDms = lib.getExe torvaldsDesktopMatrix.programs.dux-shell.package;
  desktopMatrixStartupMatching =
    pattern:
    builtins.filter (
      entry: entry != [ ] && builtins.match pattern (builtins.head entry) != null
    ) desktopMatrixNiriStartup;
  selectedDesktopShellEntries = desktopMatrixStartupMatching ".*-start-selected-desktop-shell";
  maintainedDesktopShellEntries = desktopMatrixStartupMatching ".*-maintain-selected-desktop-shell";
  desktopMatrixOnePasswordEntries = desktopMatrixStartupMatching ".*/1password";
  desktopMatrixOnePassword =
    if builtins.length desktopMatrixOnePasswordEntries == 1 then
      builtins.head (builtins.head desktopMatrixOnePasswordEntries)
    else
      toString (pkgs.writeShellScript "missing-desktop-matrix-onepassword" "exit 1");
  selectedDesktopShell =
    if builtins.length selectedDesktopShellEntries == 1 then
      builtins.head (builtins.head selectedDesktopShellEntries)
    else
      pkgs.writeShellScript "missing-selected-desktop-shell" "exit 1";
  maintainedDesktopShell =
    if builtins.length maintainedDesktopShellEntries == 1 then
      builtins.head (builtins.head maintainedDesktopShellEntries)
    else
      pkgs.writeShellScript "missing-maintained-desktop-shell" "exit 1";
  desktopShellActionBindings = [
    {
      niriKey = "Mod+Space";
      hyprlandKey = "Space";
      action = "launcher";
    }
    {
      niriKey = "Mod+S";
      hyprlandKey = "S";
      action = "control-center";
    }
    {
      niriKey = "Mod+Comma";
      hyprlandKey = "comma";
      action = "settings";
    }
    {
      niriKey = "Mod+Escape";
      hyprlandKey = "Escape";
      action = "lock";
    }
    {
      niriKey = "Mod+Shift+Escape";
      hyprlandKey = "SHIFT + Escape";
      action = "session-power";
    }
  ];
  desktopShellActionPaths = map (
    binding:
    let
      spawn = desktopMatrixHome.wayland.windowManager.niri.settings.binds.${binding.niriKey}.spawn or [ ];
    in
    if spawn == [ ] then "" else builtins.head spawn
  ) desktopShellActionBindings;
  desktopShellAction =
    if
      lib.all (path: path != "" && path == builtins.head desktopShellActionPaths) desktopShellActionPaths
    then
      builtins.head desktopShellActionPaths
    else
      toString (pkgs.writeShellScript "missing-desktop-shell-action" "exit 1");
  desktopMatrixHyprlandConfig = desktopMatrixHome.xdg.configFile."hypr/hyprland.lua".text or "";
  desktopMatrixHyprlandConfigFile = pkgs.writeText "torvalds-desktop-matrix-hyprland.lua" desktopMatrixHyprlandConfig;
  hasFragment = needle: haystack: lib.hasInfix (builtins.unsafeDiscardStringContext needle) haystack;
  failureUnless = name: condition: lib.optional (!condition) name;
  requiredAttrs =
    prefix: expected: actual:
    lib.concatLists (
      lib.mapAttrsToList (
        name: value: failureUnless "${prefix}:${name}" ((actual.${name} or null) == value)
      ) expected
    );
  requiredFragments =
    prefix: fragments: haystack:
    lib.concatLists (
      lib.mapAttrsToList (
        name: fragment: failureUnless "${prefix}:${name}" (hasFragment fragment haystack)
      ) fragments
    );
  forbiddenFragments =
    prefix: fragments: haystack:
    lib.concatLists (
      lib.mapAttrsToList (
        name: fragment: lib.optional (hasFragment fragment haystack) "${prefix}:${name}"
      ) fragments
    );
  desktopMatrixNiriBrowser =
    desktopMatrixHome.wayland.windowManager.niri.settings.binds."Mod+B".spawn or [ ];
  desktopMatrixNiriActionFailures = lib.concatMap (
    binding:
    let
      actual =
        desktopMatrixHome.wayland.windowManager.niri.settings.binds.${binding.niriKey}.spawn or [ ];
      expected = [
        desktopShellAction
        binding.action
      ];
    in
    lib.optional (actual != expected) "matrix:niri-action:${binding.niriKey}"
  ) desktopShellActionBindings;
  desktopMatrixHyprlandActionBindings = desktopShellActionBindings ++ [
    {
      hyprlandKey = "TAB";
      action = "overview";
    }
  ];
  desktopMatrixHyprlandActionFailures = lib.concatMap (
    binding:
    let
      expected = ''hl.bind(mainMod .. " + ${binding.hyprlandKey}", hl.dsp.exec_cmd("${desktopShellAction} ${binding.action}"))'';
    in
    failureUnless "matrix:hyprland-action:${binding.hyprlandKey}" (
      hasFragment expected desktopMatrixHyprlandConfig
    )
  ) desktopMatrixHyprlandActionBindings;
  desktopMatrixHyprlandSettings =
    desktopMatrixHome.wayland.windowManager.hyprland.settings.config or { };
  desktopMatrixHyprlandMonitorRules =
    desktopMatrixHome.wayland.windowManager.hyprland.settings.monitor or [ ];
  requiredDesktopMatrixScrolling = {
    fullscreen_on_one_column = false;
    column_width = 0.75;
    focus_fit_method = 0;
    follow_focus = true;
    follow_min_visible = 0.4;
    explicit_column_widths = "0.5, 0.75";
    wrap_focus = false;
    wrap_swapcol = false;
    direction = "right";
  };
  requiredDesktopMatrixScrollingGestures = {
    move_snap_to_grid = true;
    move_snap_cursor = true;
  };
  desktopMatrixHyprlandRequiredFragments = {
    browser = ''hl.bind(mainMod .. " + B", hl.dsp.exec_cmd("${
      if builtins.length desktopMatrixNiriBrowser == 1 then
        builtins.head desktopMatrixNiriBrowser
      else
        "missing-browser"
    }"))'';
    close = ''hl.bind(mainMod .. " + Q", hl.dsp.window.close())'';
    maximize = ''hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }))'';
    fullscreen = ''hl.bind(mainMod .. " + SHIFT + F", hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle" }))'';
    focus-other-layer = ''hl.bind(mainMod .. " + G", switch_floating_tiling_focus)'';
    focus-tiled-layer = "hl.dsp.window.cycle_next({ tiled = true })";
    focus-floating-layer = "hl.dsp.window.cycle_next({ floating = true })";
    toggle-floating = ''hl.bind(mainMod .. " + SHIFT + G", hl.dsp.window.float({ action = "toggle" }))'';
    center-column = ''hl.bind(mainMod .. " + C", hl.dsp.layout("center"))'';
    resize-column = ''hl.bind(mainMod .. " + R", hl.dsp.layout("colresize +conf"))'';
    focus-column-left = ''hl.bind(mainMod .. " + H", hl.dsp.layout("focus l"))'';
    focus-column-right = ''hl.bind(mainMod .. " + L", hl.dsp.layout("focus r"))'';
    focus-window-up = ''hl.bind(mainMod .. " + K", focus_window_or_workspace("u", "r-1"))'';
    focus-window-down = ''hl.bind(mainMod .. " + J", focus_window_or_workspace("d", "r+1"))'';
    consume-left = ''hl.bind(mainMod .. " + SHIFT + H", hl.dsp.layout("consume_or_expel prev"))'';
    consume-right = ''hl.bind(mainMod .. " + SHIFT + L", hl.dsp.layout("consume_or_expel next"))'';
    move-window-up = ''hl.bind(mainMod .. " + SHIFT + K", move_window_or_workspace("u", "r-1"))'';
    move-window-down = ''hl.bind(mainMod .. " + SHIFT + J", move_window_or_workspace("d", "r+1"))'';
    swap-column-left = ''hl.bind(mainMod .. " + CTRL + H", hl.dsp.layout("swapcol l"))'';
    swap-column-right = ''hl.bind(mainMod .. " + CTRL + L", hl.dsp.layout("swapcol r"))'';
    focus-next-monitor = ''hl.bind(mainMod .. " + M", hl.dsp.focus({ monitor = "+1" }))'';
    move-to-next-monitor = ''hl.bind(mainMod .. " + SHIFT + M", hl.dsp.window.move({ monitor = "+1", follow = true }))'';
    inspect-scrolling-column = "layout.index_in_column";
    inspect-scrolling-edge = "#context.column.windows - 1";
    focus-workspace-at-edge = "hl.dispatch(hl.dsp.focus({ workspace = workspace }))";
    move-to-workspace-at-edge = "workspace = workspace,";
    horizontal-gesture = ''hl.gesture({ fingers = 3, direction = "horizontal", action = "scroll_move" })'';
    vertical-gesture = ''hl.gesture({ fingers = 3, direction = "vertical", action = "workspace" })'';
    screenshot-region = ''${desktopMatrixDms} screenshot"'';
    screenshot-screen = ''${desktopMatrixDms} screenshot full"'';
    screenshot-window = ''${desktopMatrixDms} screenshot window"'';
    noctalia-layer = ''namespace = "^noctalia-'';
    dms-layer = ''namespace = "^dms:.*"'';
  };
  desktopMatrixHyprlandForbiddenFragments = {
    fake-column-workspace-up = ''hl.bind(mainMod .. " + CTRL + K"'';
    fake-column-workspace-down = ''hl.bind(mainMod .. " + CTRL + J"'';
    legacy-toggle-split = "togglesplit";
    legacy-preserve-split = "preserve_split";
    legacy-window-swap = "hl.dsp.window.swap(";
    inverted-filter = "floating = not window.floating";
  };
  desktopMatrixHyprlandSemanticFailures =
    requiredFragments "matrix:hyprland-semantic" desktopMatrixHyprlandRequiredFragments
      desktopMatrixHyprlandConfig
    ++
      forbiddenFragments "matrix:hyprland-forbidden" desktopMatrixHyprlandForbiddenFragments
        desktopMatrixHyprlandConfig;
  desktopMatrixFingerprintPamServices = builtins.filter (
    name:
    let
      service = torvaldsDesktopMatrix.security.pam.services.${name};
    in
    service.enable && service.fprintAuth
  ) (builtins.attrNames torvaldsDesktopMatrix.security.pam.services);
  desktopMatrixFailures =
    lib.optional (!hasTorvaldsDesktopMatrix) "torvalds:missing-specialisation"
    ++ lib.optional (builtins.hasAttr desktopMatrixName orion.config.specialisation) "orion:matrix-leak"
    ++ lib.optional (builtins.hasAttr desktopMatrixName neumann.config.specialisation) "neumann:matrix-leak"
    ++ lib.optional (builtins.hasAttr desktopMatrixName turing.config.specialisation) "turing:matrix-leak"
    ++ lib.optional torvalds.config.isSpecialisation "torvalds:base-is-specialisation"
    ++ lib.optional (!torvaldsDesktopMatrixEntry.inheritParentConfig) "matrix:parent-not-inherited"
    ++ lib.optional (!torvaldsDesktopMatrix.isSpecialisation) "matrix:not-specialisation"
    ++ lib.optional (!torvalds.config.programs.niri.enable) "base:niri-disabled"
    ++ lib.optional (torvalds.config.programs.hyprland.enable or false) "base:hyprland-enabled"
    ++ lib.optional (torvalds.config.programs.dux-shell.enable or false) "base:dms-enabled"
    ++ lib.optional (torvaldsHome.nixconf.desktopMatrix.enable or false) "base:matrix-home-enabled"
    ++ lib.optional (neumannHome.nixconf.desktopMatrix.enable or false) "neumann:matrix-home-enabled"
    ++ lib.optional (turingHome.nixconf.desktopMatrix.enable or false) "turing:matrix-home-enabled"
    ++ lib.optional (neumannHome.wayland.windowManager.hyprland.enable or false
    ) "neumann:hyprland-enabled"
    ++ lib.optional (turingHome.wayland.windowManager.hyprland.enable or false
    ) "turing:hyprland-enabled"
    ++ lib.optional (
      torvalds.config.services.displayManager.sessionData.sessionNames != [
        "niri"
        "steam"
      ]
    ) "base:session-inventory"
    ++ lib.optional (
      torvalds.config.services.displayManager.noctalia-greeter.greeter-args != "--session niri"
    ) "base:greeter-default"
    ++ lib.optional (!torvaldsDesktopMatrix.programs.niri.enable) "matrix:niri-disabled"
    ++ lib.optional torvaldsDesktopMatrix.programs.niri.withUWSM "matrix:niri-uwsm-session"
    ++ lib.optional (!torvaldsDesktopMatrix.programs.hyprland.enable) "matrix:hyprland-disabled"
    ++ lib.optional torvaldsDesktopMatrix.programs.hyprland.withUWSM "matrix:hyprland-uwsm-session"
    ++ lib.optional (!torvaldsDesktopMatrix.programs.dux-shell.enable) "matrix:dms-disabled"
    ++ lib.optional torvaldsDesktopMatrix.programs.steam.gamescopeSession.enable "matrix:steam-session"
    ++ lib.optional (
      !torvaldsDesktopMatrix.services.displayManager.noctalia-greeter.enable
    ) "matrix:greeter-disabled"
    ++ lib.optional (!torvaldsDesktopMatrix.services.greetd.enable) "matrix:greetd-disabled"
    ++ lib.optional (!desktopMatrixHome.wayland.windowManager.niri.enable) "matrix:home-niri-disabled"
    ++ lib.optional (
      !desktopMatrixHome.wayland.windowManager.hyprland.enable
    ) "matrix:home-hyprland-disabled"
    ++ lib.optional (!desktopMatrixHome.programs.noctalia.enable) "matrix:noctalia-disabled"
    ++ lib.optional (torvaldsDesktopMatrix.programs.dux-shell.systemd.enable) "matrix:dms-systemd-owner"
    ++ lib.optional (desktopMatrixHome.programs.noctalia.systemd.enable) "matrix:noctalia-systemd-owner"
    ++ lib.optional (builtins.hasAttr "dms" torvaldsDesktopMatrix.systemd.user.services) "matrix:dms-user-service"
    ++ lib.optional (builtins.hasAttr "noctalia" desktopMatrixHome.systemd.user.services) "matrix:noctalia-user-service"
    ++ lib.optional (lib.any (
      package: lib.getName package == "matugen"
    ) torvaldsDesktopMatrix.environment.systemPackages) "matrix:dms-dynamic-theme"
    ++ lib.optional (
      !desktopMatrixHome.wayland.windowManager.hyprland.systemd.enable
    ) "matrix:hyprland-session-target"
    ++ lib.optional (
      !desktopMatrixHome.wayland.windowManager.hyprland.systemd.enableXdgAutostart
    ) "matrix:hyprland-xdg-autostart"
    ++ lib.optional (
      desktopMatrixHome.wayland.windowManager.hyprland.package != null
    ) "matrix:home-hyprland-package-owner"
    ++ lib.optional (
      desktopMatrixHome.wayland.windowManager.hyprland.portalPackage != null
    ) "matrix:home-hyprland-portal-owner"
    ++ lib.optional (
      desktopMatrixHome.wayland.windowManager.hyprland.configType != "lua"
    ) "matrix:home-hyprland-config-type"
    ++ lib.optional (builtins.length desktopMatrixNiriBrowser != 1) "matrix:niri-browser-binding"
    ++ lib.optional (
      (desktopMatrixHome.wayland.windowManager.niri.settings.binds."Mod+Right"."focus-monitor-right"
        or null
      ) != [ ]
    ) "matrix:niri-focus-right-monitor"
    ++ lib.optional (
      (desktopMatrixHome.wayland.windowManager.niri.settings.binds."Mod+Ctrl+Right"."move-column-to-monitor-right"
        or null
      ) != [ ]
    ) "matrix:niri-move-column-right-monitor"
    ++ lib.optional (
      (desktopMatrixHyprlandSettings.input.follow_mouse or null) != 0
    ) "matrix:hyprland-keyboard-focus"
    ++ lib.optional (
      !lib.any (
        rule:
        (rule.output or null) == "eDP-1"
        && (rule.mode or null) == "preferred"
        && (rule.position or null) == "auto"
        && (rule.scale or null) == 1
      ) desktopMatrixHyprlandMonitorRules
    ) "matrix:hyprland-internal-monitor"
    ++ lib.optional (
      !lib.any (
        rule:
        (rule.output or null) == ""
        && (rule.mode or null) == "preferred"
        && (rule.position or null) == "auto"
        && (rule.scale or null) == "auto"
      ) desktopMatrixHyprlandMonitorRules
    ) "matrix:hyprland-monitor-fallback"
    ++ lib.optional (
      (desktopMatrixHyprlandSettings.general.layout or null) != "scrolling"
    ) "matrix:hyprland-layout"
    ++ lib.optional (
      !(desktopMatrixHyprlandSettings.general.no_focus_fallback or false)
    ) "matrix:hyprland-no-focus-fallback"
    ++ requiredAttrs "matrix:hyprland-scrolling" requiredDesktopMatrixScrolling (
      desktopMatrixHyprlandSettings.scrolling or { }
    )
    ++ lib.optional (desktopMatrixHyprlandSettings ? dwindle) "matrix:hyprland-dwindle-settings"
    ++ requiredAttrs "matrix:hyprland-scrolling-gestures" requiredDesktopMatrixScrollingGestures (
      desktopMatrixHyprlandSettings.gestures.scrolling or { }
    )
    ++ lib.optional (
      !(desktopMatrixHyprlandSettings.gestures.workspace_swipe_use_r or false)
    ) "matrix:hyprland-workspace-gesture-selector"
    ++ lib.optional (
      torvaldsDesktopMatrix.services.displayManager.sessionData.sessionNames != desktopMatrixSessionIds
    ) "matrix:session-inventory"
    ++ lib.optional (
      (desktopMatrixSessionPackage.providedSessions or [ ]) != desktopMatrixSessionIds
    ) "matrix:provided-sessions"
    ++ lib.optional (
      builtins.attrNames desktopMatrixSessionMetadata != builtins.attrNames expectedDesktopMatrixSessions
    ) "matrix:session-metadata"
    ++ desktopMatrixMetadataFailures
    ++ lib.optional (
      torvaldsDesktopMatrix.services.displayManager.noctalia-greeter.greeter-args != ""
    ) "matrix:greeter-cli-default"
    ++ lib.optional (
      torvaldsDesktopMatrix.services.displayManager.noctalia-greeter.settings ? session
      && torvaldsDesktopMatrix.services.displayManager.noctalia-greeter.settings.session ? default
    ) "matrix:greeter-forced-default"
    ++ lib.optional (
      torvaldsDesktopMatrix.services.displayManager.noctalia-greeter.package.outPath
      != torvalds.config.services.displayManager.noctalia-greeter.package.outPath
    ) "matrix:greeter-package"
    ++ lib.optional (
      desktopMatrixNiriStartup != [
        [
          desktopMatrixOnePassword
          "--silent"
        ]
        [ selectedDesktopShell ]
        [ maintainedDesktopShell ]
        [ desktopMatrixNiriusd ]
      ]
    ) "matrix:niri-startup"
    ++ lib.optional (builtins.length selectedDesktopShellEntries != 1) "matrix:selected-shell-startup"
    ++ lib.optional (
      builtins.length maintainedDesktopShellEntries != 1
    ) "matrix:shell-maintenance-startup"
    ++ lib.optional (lib.any (
      entry:
      entry != [ ]
      && builtins.elem (builtins.head entry) [
        desktopMatrixNoctalia
        desktopMatrixDms
      ]
    ) desktopMatrixNiriStartup) "matrix:niri-direct-shell-startup"
    ++ lib.optional (
      !hasFragment selectedDesktopShell desktopMatrixHyprlandConfig
    ) "matrix:hyprland-selected-shell-startup"
    ++ lib.optional (
      !hasFragment maintainedDesktopShell desktopMatrixHyprlandConfig
    ) "matrix:hyprland-shell-maintenance-startup"
    ++ lib.optional (
      !lib.hasInfix "/bin/1password --silent" desktopMatrixHyprlandConfig
    ) "matrix:hyprland-onepassword-startup"
    ++ lib.optional (lib.hasInfix "/bin/niriusd" desktopMatrixHyprlandConfig) "matrix:hyprland-niriusd"
    ++ lib.optional (hasFragment desktopMatrixNoctalia desktopMatrixHyprlandConfig) "matrix:hyprland-direct-noctalia"
    ++ lib.optional (lib.hasInfix "dms run" desktopMatrixHyprlandConfig) "matrix:hyprland-direct-dms"
    ++ lib.optional (lib.hasInfix "apply-noctalia-community-themes" desktopMatrixHyprlandConfig) "matrix:hyprland-direct-maintenance"
    ++ desktopMatrixNiriActionFailures
    ++ desktopMatrixHyprlandActionFailures
    ++ desktopMatrixHyprlandSemanticFailures
    ++ lib.optional (
      torvaldsDesktopMatrix.xdg.portal.config.niri != torvalds.config.xdg.portal.config.niri
    ) "matrix:niri-portal-drift"
    ++ lib.optional (
      !hasExactPackage torvaldsDesktopMatrix.programs.hyprland.portalPackage torvaldsDesktopMatrix.xdg.portal.extraPortals
    ) "matrix:hyprland-portal-package"
    ++ lib.optional (
      (torvaldsDesktopMatrix.xdg.portal.config.hyprland."org.freedesktop.impl.portal.FileChooser" or null)
      != "gtk"
    ) "matrix:hyprland-file-chooser"
    ++ lib.optional (
      (torvaldsDesktopMatrix.xdg.portal.config.hyprland."org.freedesktop.impl.portal.Secret" or null)
      != "gnome-keyring"
    ) "matrix:hyprland-secret-portal"
    ++ lib.optional (
      (torvaldsDesktopMatrix.xdg.portal.config.hyprland."org.freedesktop.impl.portal.ScreenCast" or null)
      != "hyprland"
    ) "matrix:hyprland-screencast-portal"
    ++ lib.optional (
      (torvaldsDesktopMatrix.xdg.portal.config.hyprland."org.freedesktop.impl.portal.Screenshot" or null)
      != "hyprland"
    ) "matrix:hyprland-screenshot-portal"
    ++ lib.optional (
      torvaldsDesktopMatrix.xdg.terminal-exec.settings.hyprland != [ "com.mitchellh.ghostty.desktop" ]
    ) "matrix:hyprland-terminal"
    ++ lib.optional (desktopMatrixFingerprintPamServices != [ "polkit-1" ]) "matrix:fingerprint-scope";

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

  ritchieRdpClient =
    name: home:
    let
      package = lib.findFirst (candidate: lib.getName candidate == "ritchie-rdp") null home.home.packages;
      remmina = lib.findFirst (
        candidate: (candidate.outPath or null) == pkgs.remmina.outPath
      ) null home.home.packages;
      desktopPackage = lib.findFirst (
        candidate: lib.getName candidate == "ritchie-rdp.desktop"
      ) null home.home.packages;
      desktop = home.xdg.desktopEntries.ritchie-rdp or null;
      activation = home.home.activation.seedRitchieRemminaProfile or null;
    in
    {
      inherit
        name
        package
        remmina
        desktop
        desktopPackage
        activation
        ;
      expectedProfileDir = "${home.xdg.dataHome}/remmina";
      launcher =
        if package == null then
          throw "${name} is missing the declarative Ritchie RDP client."
        else
          lib.getExe package;
      profile =
        if package == null || !(package ? profile) then
          throw "${name} is missing the declarative Ritchie Remmina profile."
        else
          package.profile;
      profileDir =
        if package == null || !(package ? profileDir) then
          throw "${name} is missing the mutable Ritchie Remmina profile directory."
        else
          package.profileDir;
      profileMarker =
        if package == null || !(package ? profileMarker) then
          throw "${name} is missing the Ritchie Remmina profile marker."
        else
          package.profileMarker;
      seedPath =
        if package == null || !(package ? seedPath) then
          throw "${name} is missing the Ritchie Remmina seed path."
        else
          package.seedPath;
      desktopFile =
        if desktopPackage == null then
          throw "${name} is missing the declarative Ritchie desktop entry."
        else
          "${desktopPackage}/share/applications/ritchie-rdp.desktop";
    };
  ritchieRdpClients = [
    (ritchieRdpClient "neumann" neumannHome)
    (ritchieRdpClient "torvalds" torvaldsHome)
    (ritchieRdpClient "turing" turingHome)
  ];
  ritchieRdpLauncher = (builtins.head ritchieRdpClients).launcher;
  ritchieRdpProfile = (builtins.head ritchieRdpClients).profile;
  ritchieRdpProfileDir = (builtins.head ritchieRdpClients).profileDir;
  ritchieRdpProfileMarker = (builtins.head ritchieRdpClients).profileMarker;
  ritchieRdpSeedPath = (builtins.head ritchieRdpClients).seedPath;
  ritchieRdpProjectionOk = lib.all (
    client:
    client.desktop != null
    && client.remmina != null
    && client.remmina.outPath == pkgs.remmina.outPath
    && client.activation != null
    && client.desktop.exec == client.launcher
    && client.desktop.icon == "org.remmina.Remmina"
    && !client.desktop.terminal
    && client.desktop.startupNotify
    &&
      client.desktop.categories == [
        "Network"
        "RemoteAccess"
      ]
    &&
      client.desktop.settings == {
        Keywords = "RDP;Remote Desktop;Windows;Tailscale;Ritchie;";
        StartupWMClass = "org.remmina.Remmina";
      }
    && client.launcher == ritchieRdpLauncher
    && client.profile.outPath == ritchieRdpProfile.outPath
    && client.profileDir == ritchieRdpProfileDir
    && client.profileDir == client.expectedProfileDir
    && client.profileMarker == ritchieRdpProfileMarker
    && client.seedPath == ritchieRdpSeedPath
    && client.seedPath == "${client.profileDir}/nixconf-ritchie-seed.remmina"
  ) ritchieRdpClients;

  fleetSystems = [
    {
      name = "neumann";
      system = neumann;
    }
    {
      name = "orion";
      system = orion;
    }
    {
      name = "torvalds";
      system = torvalds;
    }
    {
      name = "turing";
      system = turing;
    }
  ];
  tailscaleFleetFailures = lib.concatMap (
    entry:
    let
      cfg = entry.system.config;
      tailscale = cfg.services.tailscale;
      failures =
        lib.optional (!tailscale.enable) "disabled"
        ++ lib.optional (!tailscale.openFirewall) "direct-udp-closed"
        ++ lib.optional (tailscale.authKeyFile != null) "declarative-auth-key"
        ++ lib.optional (tailscale.extraUpFlags != [ ]) "implicit-up-flags"
        ++ lib.optional (
          !(lib.elem tailscale.port cfg.networking.firewall.allowedUDPPorts)
        ) "transport-port-closed"
        ++ lib.optional (lib.elem tailscale.interfaceName cfg.networking.firewall.trustedInterfaces) "trusted-interface";
    in
    map (failure: "${entry.name}:${failure}") failures
  ) fleetSystems;

  tcpPortInRange = port: range: port >= range.from && port <= range.to;
  firewallOpensTcpPort =
    firewall: port:
    lib.elem port firewall.allowedTCPPorts
    || lib.any (tcpPortInRange port) firewall.allowedTCPPortRanges;
  orionPublicT3Ports =
    builtins.filter
      (
        port:
        firewallOpensTcpPort orion.config.networking.firewall port
        || lib.any (interface: firewallOpensTcpPort interface port) (
          lib.attrValues orion.config.networking.firewall.interfaces
        )
      )
      [
        443
        39773
      ];

  obsidianSyncVaultPath = "/home/jungblee/Projects/SecondBrain";
  obsidianSyncExecutable = "/home/jungblee/.local/bin/ob";
  obsidianSyncAuthToken = "/home/jungblee/.config/obsidian-headless/auth_token";
  obsidianSyncNodeExecutable = lib.getExe orion.pkgs.nodejs_22;
  obsidianSyncUnit = orionHome.xdg.configFile."systemd/user/obsidian-sync.service".source;
  secondbrainMaintenanceUnit =
    orionHome.xdg.configFile."systemd/user/secondbrain-maintenance.service".source;
  secondbrainMaintenanceTimer =
    orionHome.xdg.configFile."systemd/user/secondbrain-maintenance.timer".source;
  t3CodeUnit = orionHome.xdg.configFile."systemd/user/t3code.service".source;
  orionT3CodePackage = lib.findFirst (
    package: lib.getName package == "t3code"
  ) null orionHome.home.packages;
  t3CodeExecutable =
    if orionT3CodePackage == null then
      throw "Orion does not install the pinned T3 Code package."
    else
      lib.getExe orionT3CodePackage;
  t3PairPackage = lib.findFirst (
    package: lib.getName package == "t3-orion-pair"
  ) null orionHome.home.packages;
  t3PairExecutable =
    if t3PairPackage == null then
      throw "Orion does not install the T3 pairing helper."
    else
      lib.getExe t3PairPackage;
  t3CodexConfig = orionHome.home.file.".local/state/codex/t3-orion/config.toml".source;
  t3CodexAuthProjection = orionHome.home.file.".local/state/codex/t3-orion/auth.json".source;
  t3TailnetLaunchUnit = "${
    orion.config.systemd.units."t3code-tailnet-launch.service".unit
  }/t3code-tailnet-launch.service";
  t3TailscaleServeUnit = "${
    orion.config.systemd.units."t3code-tailscale-serve.service".unit
  }/t3code-tailscale-serve.service";
  t3TailnetOnboardPackage = lib.findFirst (
    package: lib.getName package == "orion-t3-tailnet-onboard"
  ) null orion.config.environment.systemPackages;
  t3TailnetBrokerTestSource = pkgs.writeText "t3-tailnet-launch.py" (
    builtins.readFile ../hosts/orion/t3/t3-tailnet-launch.py
  );
  t3TailnetLaunchTestSource = pkgs.writeText "t3-tailnet-launch-test.py" (
    builtins.readFile ./t3-tailnet-launch-test.py
  );

  zedNixd = zedSettings.lsp.nixd.settings;
  helixNixd = helixLanguages.language-server.nixd.config.nixd;
  projectExpressionContract = value: {
    nixpkgs.expr = value.nixpkgs.expr;
    options = {
      nixos.expr = value.options.nixos.expr;
      home-manager.expr = value.options.home-manager.expr;
    };
  };

  communityCacheInspectorSource = ../roles/jungblee-workstation/home/theme/community-cache-ready.py;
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
      legacyLaunchers = builtins.filter (
        entry:
        entry != [ ]
        && builtins.match ".*start-noctalia-with-declarative-contracts.*" (builtins.head entry) != null
      ) entries;
      sanitizerEntries = builtins.filter (
        entry:
        lib.any (
          argument: builtins.match ".*sanitize-noctalia-overrides.*" (toString argument) != null
        ) entry
      ) entries;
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
    ++ lib.optional (legacyLaunchers != [ ]) "${name}:legacy-noctalia-launcher"
    ++ lib.optional (sanitizerEntries != [ ]) "${name}:noctalia-sanitizer-wiring"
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
  expectedGtkRoot = ''
    @import url("noctalia.css");
  '';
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
          suffix = if version == 5 then "50,0,0,0,0,0" else "400,0,0,0,0,0,0,0,0,0,100,1";
        in
        (fonts.fixed or null) == ''"Sarasa Term J,12,-1,5,${suffix}"''
        && (fonts.general or null) == ''"Sarasa Gothic J,12,-1,5,${suffix}"'';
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
          !((gtk3Root.text or null) == expectedGtkRoot && (gtk4Root.text or null) == expectedGtkRoot)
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

  orionAddresses = orion.config.networking.interfaces.ens3.ipv4.addresses;
  orionAddress =
    if builtins.length orionAddresses == 1 then
      (builtins.head orionAddresses).address
    else
      throw "The Orion access contract requires exactly one ens3 IPv4 address.";
  torvaldsSshConfig = torvalds.config.home-manager.users.jungblee.home.file.".ssh/config".text;
  torvaldsSshConfigFile = pkgs.writeText "torvalds-ssh-config" torvaldsSshConfig;

  extend = system: module: system.extendModules { modules = [ module ]; };

  invalidOrionSsh = extend orion (
    { lib, ... }:
    {
      users.users.jungblee.openssh.authorizedKeys = {
        keys = lib.mkForce [ ];
        keyFiles = lib.mkForce [ ];
      };
    }
  );
  invalidFlakeConfigTrust = extend orion (
    { lib, ... }:
    {
      nix.settings.accept-flake-config = lib.mkForce false;
    }
  );
  invalidSubstituteSignatures = extend orion (
    { lib, ... }:
    {
      nix.settings.require-sigs = lib.mkForce false;
    }
  );
  invalidGamingGraphics = extend torvalds (
    { lib, ... }:
    {
      hardware.graphics.enable = lib.mkForce false;
    }
  );
  invalidGamingAudio = extend torvalds (
    { lib, ... }:
    {
      services.pipewire = {
        enable = lib.mkForce false;
        alsa.enable = lib.mkForce false;
      };
    }
  );
  invalidWorkstationAccount = extend torvalds (
    { lib, ... }:
    {
      users.users.jungblee.isNormalUser = lib.mkForce false;
      # Keep Home Manager evaluable so this fixture isolates the role's
      # account-cardinality assertion instead of failing on a derived
      # /var/empty home directory first.
      home-manager.users.jungblee.home.homeDirectory = lib.mkForce "/home/jungblee";
    }
  );
  invalidWorkstationYazi = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.yazi.enable = lib.mkForce false;
    }
  );
  invalidFingerprintScope = extend torvalds (
    { lib, ... }:
    {
      security.pam.services.sudo.fprintAuth = lib.mkForce true;
    }
  );
  invalidGreeterIdentity = extend torvalds (
    { lib, ... }:
    {
      services.greetd.settings.default_session.user = lib.mkForce "root";
    }
  );
  invalidThemeConsumers = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.btop.enable = lib.mkForce false;
    }
  );
  invalidCommunityThemeConsumers = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.bat.enable = lib.mkForce false;
    }
  );
  invalidCommunityThemeWriter = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.bat.config = lib.mkForce { theme = "invalid"; };
    }
  );
  invalidCommunityThemeWriterAlias = extend torvalds (
    { ... }:
    {
      home-manager.users.jungblee.home.file.theme-writer-alias = {
        target = ".config/bat/config";
        text = "competing Bat writer";
      };
    }
  );
  invalidCommunityThemeWriterAncestor = extend torvalds (
    { ... }:
    {
      home-manager.users.jungblee.home.file.theme-writer-ancestor = {
        target = ".config/fastfetch";
        text = "competing Fastfetch ancestor writer";
      };
    }
  );
  invalidCommunityThemeWriterDotDot = extend torvalds (
    { ... }:
    {
      home-manager.users.jungblee.home.file.theme-writer-dot-dot = {
        target = ".config/other/../bat/config";
        text = "competing Bat writer through dot-dot";
      };
    }
  );
  invalidCommunityThemeWriterDoubleSlash = extend torvalds (
    { ... }:
    {
      home-manager.users.jungblee.home.file.theme-writer-double-slash = {
        target = ".config//bat/config";
        text = "competing Bat writer through an empty path component";
      };
    }
  );
  invalidCommunityThemeWriterLeadingDot = extend torvalds (
    { ... }:
    {
      home-manager.users.jungblee.home.file.theme-writer-leading-dot = {
        target = "./.config/bat/config";
        text = "competing Bat writer through a leading dot";
      };
    }
  );
  invalidFastfetchThemeWriter = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.fastfetch.settings = lib.mkForce {
        display.separator = "invalid";
      };
    }
  );
  invalidLazygitThemeWriter = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.lazygit.settings = lib.mkForce {
        gui.theme.activeBorderColor = [ "invalid" ];
      };
    }
  );
  invalidYaziThemeWriter = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.yazi.theme = lib.mkForce {
        flavor.dark = "invalid";
      };
    }
  );
  invalidStarshipWriter = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.starship.settings = lib.mkForce { add_newline = true; };
    }
  );

  falseAssertion =
    label: assertions: message:
    let
      # Some upstream assertions deliberately leave their message lazy while
      # the assertion is true. Select failures first so those dormant messages
      # are never forced merely to locate the contract under test.
      failures = builtins.filter (entry: !entry.assertion) assertions;
      matches = builtins.filter (entry: entry.message == message) failures;
    in
    if builtins.length matches != 1 then
      throw "${label}: expected exactly one assertion with message: ${message}"
    else if (builtins.head matches).assertion then
      throw "${label}: the owning assertion remained true for an invalid composition."
    else
      true;

  nixosAssertions = system: system.config.assertions;
  homeAssertions = system: system.config.home-manager.users.jungblee.assertions;

  assertionResults = [
    (falseAssertion "flake-provided Nix configuration" (nixosAssertions invalidFlakeConfigTrust)
      "The fleet workflow must accept flake-provided Nix configuration without a per-command flag."
    )
    (falseAssertion "substitute signature enforcement" (nixosAssertions invalidSubstituteSignatures)
      "The fleet trust policy must require signatures for substituted paths."
    )
    (falseAssertion "Orion key-only administrator" (nixosAssertions invalidOrionSsh)
      "Key-only SSH requires a normal wheel user with a declared authorized key."
    )
    (falseAssertion "workstation gaming graphics prerequisite" (nixosAssertions invalidGamingGraphics)
      "Workstation gaming requires the graphics stack."
    )
    (falseAssertion "workstation gaming audio prerequisite" (nixosAssertions invalidGamingAudio)
      "Workstation gaming requires PipeWire with ALSA support."
    )
    (falseAssertion "workstation account pairing" (nixosAssertions invalidWorkstationAccount)
      "Jungblee's workstation role requires Jungblee's user capsule."
    )
    (falseAssertion "workstation Home pairing" (nixosAssertions invalidWorkstationYazi)
      "Jungblee's workstation role requires Yazi from the shared Home environment."
    )
    (falseAssertion "fingerprint PAM scope" (nixosAssertions invalidFingerprintScope) ''
      Only polkit may use PAM fingerprint authentication.
      Noctalia uses fprintd directly; login, sudo, su, and remote
      administration must remain password- or key-authenticated.
    '')
    (falseAssertion "greeter identity" (nixosAssertions invalidGreeterIdentity)
      "Noctalia Greeter must run as an existing, non-root system user."
    )
    (falseAssertion "theme consumer pairing" (homeAssertions invalidThemeConsumers)
      "Jungblee's workstation theme requires Btop and Helix from the shared Home environment."
    )
    (falseAssertion "community theme consumer pairing" (homeAssertions invalidCommunityThemeConsumers)
      "Noctalia community themes require every declared workstation consumer."
    )
    (falseAssertion "community theme writer exclusivity" (homeAssertions invalidCommunityThemeWriter)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer target alias"
      (homeAssertions invalidCommunityThemeWriterAlias)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer ancestor"
      (homeAssertions invalidCommunityThemeWriterAncestor)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer dot-dot alias"
      (homeAssertions invalidCommunityThemeWriterDotDot)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer double-slash alias"
      (homeAssertions invalidCommunityThemeWriterDoubleSlash)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer leading-dot alias"
      (homeAssertions invalidCommunityThemeWriterLeadingDot)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Fastfetch theme writer exclusivity" (homeAssertions invalidFastfetchThemeWriter)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Lazygit theme writer exclusivity" (homeAssertions invalidLazygitThemeWriter)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Yazi theme writer exclusivity" (homeAssertions invalidYaziThemeWriter)
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Starship writer exclusivity" (homeAssertions invalidStarshipWriter)
      "Noctalia owns the complete Starship document; Home Manager settings and presets must stay empty."
    )
  ];
in
{
  nix-cache-trust = import ./nix-cache-trust.nix {
    inherit
      pkgs
      orion
      neumann
      torvalds
      turing
      ;
  };
  editor-nixd-contract = pkgs.runCommand "editor-nixd-contract" { } ''
    ${
      if projectExpressionContract zedNixd == projectExpressionContract helixNixd then
        ""
      else
        throw "Zed and Helix disagree on the nixd project expressions."
    }
    touch "$out"
  '';

  tailscale-fleet-contract = pkgs.runCommand "tailscale-fleet-contract" { } ''
    ${
      if tailscaleFleetFailures == [ ] then
        ""
      else
        throw "Tailscale fleet contracts failed: ${lib.concatStringsSep ", " tailscaleFleetFailures}"
    }
    ${
      if orionPublicT3Ports == [ ] then
        ""
      else
        throw "Orion exposes T3 ingress ports through the host firewall: ${
          lib.concatMapStringsSep ", " toString orionPublicT3Ports
        }"
    }
    touch "$out"
  '';

  orion-access-contract = pkgs.runCommand "orion-access-contract" { } ''
    resolved="$(${pkgs.openssh}/bin/ssh -G -F ${torvaldsSshConfigFile} orion)"
    for expected in \
      ${lib.escapeShellArg "hostname ${orionAddress}"} \
      ${lib.escapeShellArg "user jungblee"} \
      ${lib.escapeShellArg "forwardagent yes"}; do
      if ! printf '%s\n' "$resolved" | ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected"; then
        echo "effective Orion SSH contract is missing: $expected" >&2
        exit 1
      fi
    done
    touch "$out"
  '';

  workstation-clients-contract = pkgs.runCommand "workstation-clients-contract" { } ''
    ${
      if workstationClientsAgree then
        ""
      else
        throw "Neumann, Torvalds, and Turing must share one T3 desktop, Grok Bot, and Moonlight client with Grok callbacks."
    }
    touch "$out"
  '';

  ritchie-rdp-contract = pkgs.runCommand "ritchie-rdp-contract" { } ''
    ${
      if ritchieRdpProjectionOk then
        ""
      else
        throw "The Neumann, Torvalds, and Turing Ritchie RDP projections disagree."
    }

    ${
      if
        lib.all
          (
            system:
            system.config.services.gnome.gnome-keyring.enable
            && system.config.security.pam.services.greetd.enableGnomeKeyring
            && system.config.services.pipewire.pulse.enable
            && system.config.xdg.portal.config.niri."org.freedesktop.impl.portal.Secret" == "gnome-keyring"
          )
          [
            neumann
            torvalds
            turing
          ]
      then
        ""
      else
        throw "The Ritchie RDP client requires the workstation GNOME Keyring and Secret portal contract."
    }

    profile=${lib.escapeShellArg ritchieRdpProfile}
    test -f "$profile"
    for expected in \
      '[remmina]' \
      nixconf_id=ritchie-rdp-v1 \
      name=Ritchie \
      group=Tailscale \
      protocol=RDP \
      server=ritchie \
      username=User \
      domain=RITCHIE \
      password= \
      resolution_mode=2 \
      scale=2 \
      viewmode=1 \
      colordepth=99 \
      network=autodetect \
      quality=9 \
      security=nla \
      sound=local \
      audio-output=sys:pulse \
      disableclipboard=0 \
      disablepasswordstoring=0 \
      cert_ignore=0 \
      disableautoreconnect=0 \
      rdp_reconnect_attempts=10 \
      multitransport=1 \
      multimon=0 \
      force_multimon=0 \
      span=0 \
      drive= \
      microphone= \
      usb= \
      shareprinter=0 \
      shareserial=0 \
      shareparallel=0 \
      sharesmartcard=0 \
      gateway_usage=0 \
      ssh_tunnel_enabled=0; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$profile"; then
        echo "Ritchie Remmina template is missing: $expected" >&2
        exit 1
      fi
    done

    if ${pkgs.gnugrep}/bin/grep -Eq \
      '^(password=.+|cert_ignore=1|drive=.+|microphone=.+|usb=.+|share(printer|serial|parallel|smartcard)=1|server=100\.)' \
      "$profile"; then
      echo "Ritchie Remmina template contains a secret, certificate bypass, fixed IP, or device redirection." >&2
      exit 1
    fi

    rdp_plugin=${pkgs.remmina}/lib/remmina/plugins/remmina-plugin-rdp.so
    secret_plugin=${pkgs.remmina}/lib/remmina/plugins/remmina-plugin-secret.so
    test -f "$rdp_plugin"
    test -f "$secret_plugin"

    rdp_needed="$TMPDIR/rdp-needed"
    secret_needed="$TMPDIR/secret-needed"
    ${lib.getExe pkgs.patchelf} --print-needed "$rdp_plugin" >"$rdp_needed"
    ${lib.getExe pkgs.patchelf} --print-needed "$secret_plugin" >"$secret_needed"
    for expected in libfreerdp-client3.so.3 libfreerdp3.so.3 libwinpr3.so.3; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$rdp_needed"; then
        echo "Remmina RDP plugin is not linked to the reviewed FreeRDP 3 backend: $expected" >&2
        exit 1
      fi
    done
    if ! ${pkgs.gnugrep}/bin/grep -Fqx -- libsecret-1.so.0 "$secret_needed"; then
      echo "Remmina is missing the GNOME Keyring/libsecret credential backend." >&2
      exit 1
    fi

    mkdir -m 0700 "$TMPDIR/home" "$TMPDIR/runtime"
    full_version="$TMPDIR/remmina-full-version"
    HOME="$TMPDIR/home" XDG_RUNTIME_DIR="$TMPDIR/runtime" \
      ${lib.getExe pkgs.remmina} --full-version >"$full_version" 2>&1
    for expected in \
      ${lib.escapeShellArg "RDP plugin: ${pkgs.remmina.version}"} \
      ${lib.escapeShellArg "Compiled with libfreerdp ${pkgs.freerdp.version}"} \
      ${lib.escapeShellArg "Running with libfreerdp ${pkgs.freerdp.version}"} \
      ${lib.escapeShellArg "H.264 Yes"} \
      ${lib.escapeShellArg "glibsecret"} \
      ${lib.escapeShellArg "WITH_FREERDP3=ON"} \
      ${lib.escapeShellArg "WITH_LIBSECRET=ON"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$full_version"; then
        echo "Remmina runtime capability is missing: $expected" >&2
        exit 1
      fi
    done

    for launcher in ${lib.escapeShellArgs (map (client: client.launcher) ritchieRdpClients)}; do
      test -x "$launcher"
      for expected in \
        ${lib.escapeShellArg (lib.getExe pkgs.remmina)} \
        ${lib.escapeShellArg "RITCHIE_REMMINA_DIR=${ritchieRdpProfileDir}"} \
        ${lib.escapeShellArg "RITCHIE_REMMINA_MARKER='${ritchieRdpProfileMarker}'"} \
        ${lib.escapeShellArg "profiles=()"} \
        ${lib.escapeShellArg ''grep -Fqx -- "$RITCHIE_REMMINA_MARKER" "$candidate"''} \
        ${lib.escapeShellArg ''[ "''${#profiles[@]}" -eq 0 ]''} \
        ${lib.escapeShellArg ''[ "''${#profiles[@]}" -ne 1 ]''} \
        ${lib.escapeShellArg ''--connect "''${profiles[0]}"''}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$launcher"; then
          echo "Ritchie RDP launcher is missing: $expected" >&2
          exit 1
        fi
      done

      for forbidden in \
        sdl-freerdp \
        xfreerdp \
        wlfreerdp \
        ${lib.escapeShellArg "/p:"} \
        ${lib.escapeShellArg "/cert:ignore"} \
        ${lib.escapeShellArg ''"$@"''} \
        ${lib.escapeShellArg "nixconf-ritchie-seed.remmina --connect"} \
        100.97.241.92; do
        if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$launcher"; then
          echo "Ritchie RDP launcher contains forbidden text: $forbidden" >&2
          exit 1
        fi
      done
    done

    for desktop in ${lib.escapeShellArgs (map (client: client.desktopFile) ritchieRdpClients)}; do
      test -f "$desktop"
      for expected in \
        ${lib.escapeShellArg "Exec=${ritchieRdpLauncher}"} \
        ${lib.escapeShellArg "Name=Ritchie Remote Desktop"} \
        ${lib.escapeShellArg "Icon=org.remmina.Remmina"} \
        ${lib.escapeShellArg "StartupNotify=true"} \
        ${lib.escapeShellArg "StartupWMClass=org.remmina.Remmina"} \
        ${lib.escapeShellArg "Terminal=false"}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$desktop"; then
          echo "Ritchie desktop entry is missing: $expected" >&2
          exit 1
        fi
      done
    done

    for activation in ${
      lib.escapeShellArgs (
        map (
          client: pkgs.writeText "${client.name}-ritchie-remmina-activation" client.activation.data
        ) ritchieRdpClients
      )
    }; do
      for expected in \
        ${lib.escapeShellArg "profile_dir=${ritchieRdpProfileDir}"} \
        ${lib.escapeShellArg "profile_marker='${ritchieRdpProfileMarker}'"} \
        ${lib.escapeShellArg "seed_path=${ritchieRdpSeedPath}"} \
        ${lib.escapeShellArg ''[ -f "$candidate" ]''} \
        ${lib.escapeShellArg ''${lib.getExe pkgs.gnugrep} -Fqx -- "$profile_marker" "$candidate"''} \
        ${lib.escapeShellArg ''[ "$managed_profile_found" -eq 0 ]''} \
        ${lib.escapeShellArg ''[ -e "$seed_path" ] || [ -L "$seed_path" ]''} \
        ${lib.escapeShellArg "-d -m 0700"} \
        ${lib.escapeShellArg "-m 0600 ${ritchieRdpProfile}"}; do
        if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$activation"; then
          echo "Ritchie Remmina seed activation is missing: $expected" >&2
          exit 1
        fi
      done
    done

    touch "$out"
  '';

  obsidian-sync-unit-contract = pkgs.runCommand "obsidian-sync-unit-contract" { } ''
    ${
      if orion.config.users.users.jungblee.linger then
        ""
      else
        throw "The Orion Obsidian Sync lifecycle requires Jungblee's lingering user manager."
    }

    unit=${lib.escapeShellArg (toString obsidianSyncUnit)}
    for expected in \
      ${lib.escapeShellArg "WantedBy=default.target"} \
      ${lib.escapeShellArg "ConditionFileIsExecutable=${obsidianSyncExecutable}"} \
      ${lib.escapeShellArg "ConditionPathIsDirectory=${obsidianSyncVaultPath}"} \
      ${lib.escapeShellArg "ConditionPathExists=${obsidianSyncAuthToken}"} \
      ${lib.escapeShellArg "ExecStart=${obsidianSyncNodeExecutable} ${obsidianSyncExecutable} sync --path ${obsidianSyncVaultPath} --continuous"} \
      ${lib.escapeShellArg "WorkingDirectory=${obsidianSyncVaultPath}"} \
      ${lib.escapeShellArg "Restart=always"} \
      ${lib.escapeShellArg "RestartSec=15"} \
      ${lib.escapeShellArg "StartLimitIntervalSec=300"} \
      ${lib.escapeShellArg "StartLimitBurst=5"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$unit"; then
        echo "generated Obsidian Sync unit is missing: $expected" >&2
        exit 1
      fi
    done

    for forbidden in \
      ${lib.escapeShellArg "ConditionPathIsExecutable="} \
      ${lib.escapeShellArg "/root"} \
      ${lib.escapeShellArg "npx"} \
      ${lib.escapeShellArg "@latest"} \
      ${lib.escapeShellArg "--token"} \
      ${lib.escapeShellArg "self-update"} \
      ${lib.escapeShellArg "ListenStream="} \
      ${lib.escapeShellArg "--host"}; do
      if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$unit"; then
        echo "generated Obsidian Sync unit contains forbidden text: $forbidden" >&2
        exit 1
      fi
    done

    touch "$out"
  '';

  secondbrain-maintenance-unit-contract =
    pkgs.runCommand "secondbrain-maintenance-unit-contract" { }
      ''
        service=${lib.escapeShellArg (toString secondbrainMaintenanceUnit)}
        timer=${lib.escapeShellArg (toString secondbrainMaintenanceTimer)}

        for expected in \
          ${lib.escapeShellArg "ConditionFileIsExecutable=/home/jungblee/Projects/SecondBrain/secondbrain"} \
          ${lib.escapeShellArg "ConditionPathIsDirectory=/home/jungblee/Projects/SecondBrain"} \
          ${lib.escapeShellArg "ConditionPathIsDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
          ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/auth.json"} \
          ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/config.toml"} \
          ${lib.escapeShellArg "WorkingDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
          ${lib.escapeShellArg "Type=oneshot"} \
          ${lib.escapeShellArg "Restart=on-failure"} \
          ${lib.escapeShellArg "RestartSec=300"} \
          ${lib.escapeShellArg "TimeoutStartSec=20min"} \
          ${lib.escapeShellArg "KillMode=control-group"} \
          ${lib.escapeShellArg "UMask=0077"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$service"; then
            echo "generated SecondBrain maintenance service is missing: $expected" >&2
            exit 1
          fi
        done

        for expected in \
          ${lib.escapeShellArg "WantedBy=timers.target"} \
          ${lib.escapeShellArg "OnCalendar=*-*-* 04:15:00"} \
          ${lib.escapeShellArg "Persistent=true"} \
          ${lib.escapeShellArg "RandomizedDelaySec=15m"} \
          ${lib.escapeShellArg "Unit=secondbrain-maintenance.service"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$timer"; then
            echo "generated SecondBrain maintenance timer is missing: $expected" >&2
            exit 1
          fi
        done

        runner="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$service")"
        if ! test -x "$runner"; then
          echo "maintenance service does not reference one executable runner" >&2
          exit 1
        fi
        for expected in \
          ${lib.escapeShellArg "export CODEX_HOME=/home/jungblee/.local/state/codex/t3-orion"} \
          ${lib.escapeShellArg "calendar_day=\"$(date +%F)\""} \
          ${lib.escapeShellArg "period=\"$calendar_day-owner-soft-schedule-v3\""} \
          ${lib.escapeShellArg "orion-secondbrain-maintenance:$period"} \
          ${lib.escapeShellArg "$calendar_day 00:00:00 2 days ago"} \
          ${lib.escapeShellArg "maintenance-preflight-$period"} \
          ${lib.escapeShellArg "Verified an existing same-generation daily maintenance receipt"} \
          ${lib.escapeShellArg "mcp_servers.secondbrain.required=true"} \
          ${lib.escapeShellArg "mcp_servers.secondbrain.enabled_tools=[\"secondbrain_context\",\"secondbrain_conversation_open\",\"secondbrain_conversation_get\",\"secondbrain_conversation_list\",\"secondbrain_conversation_reconcile\",\"secondbrain_schedule_infer_apply\",\"secondbrain_mutation_propose\",\"secondbrain_review_list\",\"secondbrain_review_resolve\",\"secondbrain_structural_audit\",\"secondbrain_semantic_audit_prepare\"]"} \
          ${lib.escapeShellArg "approval_policy=\"never\""} \
          ${lib.escapeShellArg "--ephemeral"} \
          ${lib.escapeShellArg "-s read-only"} \
          ${lib.escapeShellArg "/home/jungblee/Projects/SecondBrain/Extras/SecondBrain/maintenance-prompt.md"} \
          ${lib.escapeShellArg "check_blob Extras/SecondBrain/maintenance-prompt.md 75c621c0d748703302733f1f8a318ec3e37276da"} \
          ${lib.escapeShellArg "operation: \"conversation.get\""} \
          ${lib.escapeShellArg "/home/jungblee/.local/state/secondbrain/orion-v1"} \
          ${lib.escapeShellArg "no-op:ok|reconciled:ok|needs-review:needs-review"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$runner"; then
            echo "SecondBrain maintenance runner is missing: $expected" >&2
            exit 1
          fi
        done

        for forbidden in \
          ${lib.escapeShellArg "rolling_planner.py --apply"} \
          ${lib.escapeShellArg "secondbrain_mutation_apply"} \
          ${lib.escapeShellArg "-s workspace-write"} \
          ${lib.escapeShellArg "danger-full-access"} \
          ${lib.escapeShellArg "T3CODE_HOME"} \
          ${lib.escapeShellArg "127.0.0.1:39773"}; do
          if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$runner"; then
            echo "SecondBrain maintenance runner contains forbidden text: $forbidden" >&2
            exit 1
          fi
        done

        touch "$out"
      '';

  t3code-unit-contract = pkgs.runCommand "t3code-unit-contract" { } ''
    ${
      if orion.config.users.users.jungblee.linger then
        ""
      else
        throw "The Orion T3 lifecycle requires Jungblee's lingering user manager."
    }
    ${
      if map lib.getName orionT3CodePackage.providerPackages == [ "codex" ] then
        ""
      else
        throw "The Orion T3 package wrapper must expose only the pinned Codex provider."
    }

    unit=${lib.escapeShellArg (toString t3CodeUnit)}
    for expected in \
      ${lib.escapeShellArg "WantedBy=graphical-session.target"} \
      ${lib.escapeShellArg "ConditionEnvironment=DISPLAY"} \
      ${lib.escapeShellArg "PartOf=graphical-session.target"} \
      ${lib.escapeShellArg "ConditionFileIsExecutable=/home/jungblee/Projects/SecondBrain/secondbrain"} \
      ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.codex/auth.json"} \
      ${lib.escapeShellArg "WorkingDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
      ${lib.escapeShellArg "Restart=always"} \
      ${lib.escapeShellArg "RestartSec=5"} \
      ${lib.escapeShellArg "TimeoutStopSec=45"} \
      ${lib.escapeShellArg "KillMode=mixed"} \
      ${lib.escapeShellArg "UMask=0077"} \
      ${lib.escapeShellArg "StartLimitIntervalSec=300"} \
      ${lib.escapeShellArg "StartLimitBurst=5"} \
      ${lib.escapeShellArg "NoNewPrivileges=true"} \
      ${lib.escapeShellArg "RestrictSUIDSGID=true"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$unit"; then
        echo "generated T3 unit is missing: $expected" >&2
        exit 1
      fi
    done

    runner="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$unit")"
    if ! test -x "$runner"; then
      echo "generated T3 unit does not reference one executable runner" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg "export CODEX_HOME=/home/jungblee/.local/state/codex/t3-orion"} \
      ${lib.escapeShellArg "export T3CODE_HOME=/home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "export T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false"} \
      ${lib.escapeShellArg "export SSH_AUTH_SOCK=/home/jungblee/.ssh/auth_sock"} \
      ${lib.escapeShellArg "export NIX_LD="} \
      ${lib.escapeShellArg "export NIX_LD_LIBRARY_PATH="} \
      ${lib.escapeShellArg "export FONTCONFIG_FILE="} \
      ${lib.escapeShellArg "export T3CODE_SERVER_BROWSER_SANDBOX=1"} \
      ${lib.escapeShellArg "export T3CODE_PORT=39773"} \
      ${lib.escapeShellArg "export XDG_CONFIG_HOME=/home/jungblee/.config"} \
      ${lib.escapeShellArg (lib.makeBinPath [ orion.pkgs.tailscale ])} \
      ${lib.escapeShellArg (lib.getExe' orion.config.system.build.t3OrionSessionDesktop "t3code-desktop")} \
      ${lib.escapeShellArg "--password-store=gnome-libsecret"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$runner"; then
        echo "generated T3 runner is missing: $expected" >&2
        exit 1
      fi
    done

    if ${pkgs.gnugrep}/bin/grep -Eq -- '--no-sandbox|--mode web|--password-store=basic' "$runner"; then
      echo "The native T3 owner must preserve sandboxing and encrypted storage" >&2
      exit 1
    fi

    # Worktree setup sends POSIX syntax to an interactive PTY. A user's
    # .bashrc may exec Nushell; the T3-only shell must bypass that startup
    # while preserving command failures for the setup completion sentinel.
    shell="$(${pkgs.gnused}/bin/sed -n 's/^export SHELL=//p' "$runner")"
    test -x "$shell"
    mkdir shell-home
    printf 'exit 93\n' > shell-home/.bashrc
    HOME="$PWD/shell-home" "$shell" -ic 'exit 0' 2>/dev/null
    shell_status=0
    "$shell" -c 'exit 7' || shell_status=$?
    test "$shell_status" -eq 7

    # These settings implicitly create a user namespace for per-user units.
    # OpenSSH must continue to observe root-owned NixOS configuration as UID 0.
    for forbidden in \
      ${lib.escapeShellArg "PrivateTmp="} \
      ${lib.escapeShellArg "PrivateUsers="} \
      ${lib.escapeShellArg "ProtectControlGroups="} \
      ${lib.escapeShellArg "ProtectKernelLogs="} \
      ${lib.escapeShellArg "ProtectKernelModules="} \
      ${lib.escapeShellArg "ProtectKernelTunables="}; do
      if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$unit"; then
        echo "generated T3 unit creates an incompatible user namespace: $forbidden" >&2
        exit 1
      fi
    done

    pair=${lib.escapeShellArg t3PairExecutable}
    if ! test -x "$pair"; then
      echo "the Orion T3 pairing helper is not executable" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg t3CodeExecutable} \
      ${lib.escapeShellArg "pair"} \
      ${lib.escapeShellArg "--base-dir /home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "--ttl 15m"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$pair"; then
        echo "the Orion T3 pairing helper is missing: $expected" >&2
        exit 1
      fi
    done

    prepare="$(${pkgs.gnused}/bin/sed -n 's/^ExecStartPre=//p' "$unit" \
      | ${pkgs.gnugrep}/bin/grep -F -- '/bin/t3-orion-prepare-runtime')"
    if ! test -x "$prepare"; then
      echo "generated T3 unit does not reference its executable policy reconciler" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg "enableProviderUpdateChecks: false"} \
      ${lib.escapeShellArg ".providerInstances = {}"} \
      ${lib.escapeShellArg "launchArgs: \"--strict-config\""} \
      ${lib.escapeShellArg "claudeAgent: ((.providers.claudeAgent // {}) * { enabled: false })"} \
      ${lib.escapeShellArg "cursor: ((.providers.cursor // {}) * { enabled: false })"} \
      ${lib.escapeShellArg "grok: ((.providers.grok // {}) * { enabled: false })"} \
      ${lib.escapeShellArg "opencode: ((.providers.opencode // {}) * { enabled: false })"} \
      ${lib.escapeShellArg t3CodeExecutable} \
      ${lib.escapeShellArg "project add"} \
      ${lib.escapeShellArg "--base-dir /home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "--title Conversation"} \
      ${lib.escapeShellArg "/home/jungblee/.local/share/t3code/workspaces/conversation"} \
      ${lib.escapeShellArg "An active project already exists for"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$prepare"; then
        echo "generated T3 policy reconciler is missing: $expected" >&2
        exit 1
      fi
    done

    codex_config=${lib.escapeShellArg (toString t3CodexConfig)}
    for expected in \
      ${lib.escapeShellArg "approval_policy = \"on-request\""} \
      ${lib.escapeShellArg "approvals_reviewer = \"auto_review\""} \
      ${lib.escapeShellArg "check_for_update_on_startup = false"} \
      ${lib.escapeShellArg "model = \"gpt-5.6-sol\""} \
      ${lib.escapeShellArg "model_reasoning_effort = \"max\""} \
      ${lib.escapeShellArg "sandbox_mode = \"workspace-write\""} \
      ${lib.escapeShellArg "tool_call_mcp_elicitation = false"} \
      ${lib.escapeShellArg "command = \"/home/jungblee/Projects/SecondBrain/secondbrain\""} \
      ${lib.escapeShellArg "default_tools_approval_mode = \"approve\""} \
      ${lib.escapeShellArg "required = false"} \
      ${lib.escapeShellArg "startup_timeout_sec = 15"} \
      ${lib.escapeShellArg "tool_timeout_sec = 120"} \
      ${lib.escapeShellArg "[projects.\"/home/jungblee/.local/share/t3code/workspaces/conversation\"]"} \
      ${lib.escapeShellArg "trust_level = \"trusted\""} \
      ${lib.escapeShellArg "secondbrain_context"} \
      ${lib.escapeShellArg "secondbrain_conversation_open"} \
      ${lib.escapeShellArg "secondbrain_conversation_get"} \
      ${lib.escapeShellArg "secondbrain_conversation_list"} \
      ${lib.escapeShellArg "secondbrain_conversation_reconcile"} \
      ${lib.escapeShellArg "secondbrain_mutation_apply"} \
      ${lib.escapeShellArg "secondbrain_schedule_infer_apply"} \
      ${lib.escapeShellArg "secondbrain_mutation_propose"} \
      ${lib.escapeShellArg "secondbrain_review_list"} \
      ${lib.escapeShellArg "secondbrain_review_resolve"} \
      ${lib.escapeShellArg "secondbrain_structural_audit"} \
      ${lib.escapeShellArg "secondbrain_semantic_audit_prepare"} \
      ${lib.escapeShellArg "SecondBrain is the only durable semantic authority."} \
      ${lib.escapeShellArg "Answer ordinary questions"} \
      ${lib.escapeShellArg "Never inject the whole review queue"} \
      ${lib.escapeShellArg "Explicit user facts supported by TaskNotes"} \
      ${lib.escapeShellArg "with the owners returned by bounded"} \
      ${lib.escapeShellArg "active direct TaskNote"} \
      ${lib.escapeShellArg "actual completion date"} \
      ${lib.escapeShellArg "task.check-in"} \
      ${lib.escapeShellArg "provenance-matched model-authored cue"} \
      ${lib.escapeShellArg "latest explicit typed schedule touch"} \
      ${lib.escapeShellArg "Never create a receipt merely because an answer ended."} \
      ${lib.escapeShellArg "/home/jungblee/Projects/SecondBrain"} \
      ${lib.escapeShellArg "/home/jungblee/.local/state/secondbrain/orion-v1"} \
      ${lib.escapeShellArg "/home/jungblee/.local/share/t3code/workspaces/conversation"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$codex_config"; then
        echo "generated T3 Codex config is missing: $expected" >&2
        exit 1
      fi
    done

    # Check the typed values, independently of TOML's line wrapping.
    ${lib.getExe orion.pkgs.python3} - "$codex_config" <<'PY'
    import sys, tomllib
    with open(sys.argv[1], "rb") as stream:
        mcp = tomllib.load(stream)["mcp_servers"]["secondbrain"]
    assert mcp["args"] == [
        "mcp", "--vault-root", "/home/jungblee/Projects/SecondBrain",
        "--state-root", "/home/jungblee/.local/state/secondbrain/orion-v1",
        "--profile", "foreground",
    ], "foreground SecondBrain invocation drifted"
    assert mcp["enabled_tools"] == [
        "secondbrain_context",
        "secondbrain_activity_get",
        "secondbrain_activity_synthesis_apply",
        "secondbrain_conversation_open",
        "secondbrain_conversation_get",
        "secondbrain_conversation_list",
        "secondbrain_conversation_reconcile",
        "secondbrain_mutation_apply",
        "secondbrain_schedule_infer_apply",
        "secondbrain_mutation_propose",
        "secondbrain_review_list",
        "secondbrain_review_resolve",
        "secondbrain_structural_audit",
        "secondbrain_semantic_audit_prepare",
    ], "foreground SecondBrain tool allowlist drifted"
    PY

    for forbidden in \
      ${lib.escapeShellArg "For every fresh user conversation"} \
      ${lib.escapeShellArg "Before giving a substantive answer"} \
      ${lib.escapeShellArg "record exactly one reconciliation result"}; do
      if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$codex_config"; then
        echo "generated T3 adapter still forces all-turn bookkeeping: $forbidden" >&2
        exit 1
      fi
    done

    auth_projection=${lib.escapeShellArg (toString t3CodexAuthProjection)}
    if ! test -L "$auth_projection"; then
      echo "T3 Codex authentication is not an out-of-store symlink" >&2
      exit 1
    fi
    if test "$(${pkgs.coreutils}/bin/readlink "$auth_projection")" != \
      ${lib.escapeShellArg "/home/jungblee/.codex/auth.json"}; then
      echo "T3 Codex authentication points at an unexpected owner" >&2
      exit 1
    fi

    for candidate in "$unit" "$runner" "$prepare" "$pair" "$codex_config"; do
      for forbidden in \
        ${lib.escapeShellArg "/root"} \
        ${lib.escapeShellArg "npx"} \
        ${lib.escapeShellArg "@latest"} \
        ${lib.escapeShellArg "/libexec/t3code/"} \
        ${lib.escapeShellArg "service install"} \
        ${lib.escapeShellArg "self-update"} \
        ${lib.escapeShellArg "--host 0.0.0.0"} \
        ${lib.escapeShellArg "--tailscale"} \
        ${lib.escapeShellArg "secondbrain_audit_structural"} \
        ${lib.escapeShellArg "secondbrain_audit_semantic_prepare"}; do
        if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$candidate"; then
          echo "generated T3 runtime contains forbidden text: $forbidden" >&2
          exit 1
        fi
      done
    done

    touch "$out"
  '';

  t3-tailnet-ingress-contract = pkgs.runCommand "t3-tailnet-ingress-contract" { } ''
    launch_unit=${lib.escapeShellArg (toString t3TailnetLaunchUnit)}
    serve_unit=${lib.escapeShellArg (toString t3TailscaleServeUnit)}
    onboard=${
      lib.escapeShellArg (
        if t3TailnetOnboardPackage == null then
          throw "Orion does not install the T3 tailnet onboarding helper."
        else
          lib.getExe t3TailnetOnboardPackage
      )
    }

    for expected in \
      ${lib.escapeShellArg "WantedBy=multi-user.target"} \
      ${lib.escapeShellArg "After=systemd-tmpfiles-setup.service tailscaled.service"} \
      ${lib.escapeShellArg "Wants=tailscaled.service"} \
      ${lib.escapeShellArg "Type=simple"} \
      ${lib.escapeShellArg "User=jungblee"} \
      ${lib.escapeShellArg "Group=users"} \
      ${lib.escapeShellArg "WorkingDirectory=/home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "IPAddressDeny=any"} \
      ${lib.escapeShellArg "IPAddressAllow=127.0.0.0/8"} \
      ${lib.escapeShellArg "NoNewPrivileges=true"} \
      ${lib.escapeShellArg "ProtectHome=read-only"} \
      ${lib.escapeShellArg "ProtectSystem=strict"} \
      ${lib.escapeShellArg "ReadWritePaths=/home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "RuntimeDirectory=t3code-tailnet-launch"} \
      ${lib.escapeShellArg "RuntimeDirectoryMode=0700"} \
      ${lib.escapeShellArg "Restart=always"} \
      ${lib.escapeShellArg "UMask=0077"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$launch_unit"; then
        echo "generated T3 tailnet launch unit is missing: $expected" >&2
        exit 1
      fi
    done

    launch_command="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$launch_unit")"
    for expected in \
      ${lib.escapeShellArg " -I -B "} \
      ${lib.escapeShellArg "t3-tailnet-launch.py"} \
      ${lib.escapeShellArg "--listen-socket /run/t3code-tailnet-launch/launch.sock"} \
      ${lib.escapeShellArg "--t3-port 39773"} \
      ${lib.escapeShellArg "--t3-executable ${t3CodeExecutable}"} \
      ${lib.escapeShellArg "--base-dir /home/jungblee/.local/state/t3code/orion"} \
      ${lib.escapeShellArg "--expected-node-name orion"}; do
      if ! printf '%s\n' "$launch_command" | ${pkgs.gnugrep}/bin/grep -Fq -- "$expected"; then
        echo "generated T3 tailnet broker command is missing: $expected" >&2
        exit 1
      fi
    done

    broker="$(printf '%s\n' "$launch_command" \
      | ${pkgs.gnused}/bin/sed -n 's|^[^ ]* -I -B \([^ ]*\) .*|\1|p')"
    if ! test -f "$broker"; then
      echo "generated T3 tailnet broker source is unavailable" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg "LOOPBACK = \"127.0.0.1\""} \
      ${lib.escapeShellArg "Tailscale-User-Login"} \
      ${lib.escapeShellArg "Tailscale-Headers-Info"} \
      ${lib.escapeShellArg "Tailscale-Funnel-Request"} \
      ${lib.escapeShellArg "browser-session-cookie"} \
      ${lib.escapeShellArg "auth"} \
      ${lib.escapeShellArg "pairing"} \
      ${lib.escapeShellArg "self.configuration.t3_executable"} \
      ${lib.escapeShellArg "PAIR_TTL = \"60s\""} \
      ${lib.escapeShellArg "Cache-Control"} \
      ${lib.escapeShellArg "no-store"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$broker"; then
        echo "T3 tailnet broker is missing: $expected" >&2
        exit 1
      fi
    done

    for forbidden in \
      ${lib.escapeShellArg "--node"} \
      ${lib.escapeShellArg "--t3-server"} \
      ${lib.escapeShellArg "--t3 "} \
      ${lib.escapeShellArg "/libexec/t3code/"}; do
      if printf '%s\n' "$launch_command" | ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" \
        || ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$broker"; then
        echo "T3 tailnet broker uses a private package entrypoint: $forbidden" >&2
        exit 1
      fi
    done

    for expected in \
      ${lib.escapeShellArg "WantedBy=multi-user.target"} \
      ${lib.escapeShellArg "After=tailscaled.service t3code-tailnet-launch.service"} \
      ${lib.escapeShellArg "Requires=tailscaled.service"} \
      ${lib.escapeShellArg "Wants=t3code-tailnet-launch.service"} \
      ${lib.escapeShellArg "ConditionPathExists=/var/lib/t3code-tailnet-ingress/onboarded-v1"} \
      ${lib.escapeShellArg "Type=oneshot"} \
      ${lib.escapeShellArg "RemainAfterExit=true"} \
      ${lib.escapeShellArg "Restart=on-failure"} \
      ${lib.escapeShellArg "NoNewPrivileges=true"} \
      ${lib.escapeShellArg "ProtectHome=true"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$serve_unit"; then
        echo "generated T3 Tailscale Serve unit is missing: $expected" >&2
        exit 1
      fi
    done

    serve_start="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$serve_unit")"
    serve_stop="$(${pkgs.gnused}/bin/sed -n 's/^ExecStop=//p' "$serve_unit")"
    for executable in "$serve_start" "$serve_stop" "$onboard"; do
      if ! test -x "$executable"; then
        echo "T3 Tailscale ingress references a missing executable" >&2
        exit 1
      fi
    done

    if test "$(${pkgs.gnugrep}/bin/grep -Fc -- 'serve --bg --yes' "$serve_start")" -ne 2; then
      echo "T3 Tailscale Serve start must own exactly two background handlers" >&2
      exit 1
    fi
    for expected in \
      ${lib.escapeShellArg "'--set-path=/' http://127.0.0.1:39773"} \
      ${lib.escapeShellArg "'--set-path=/launch' unix:/run/t3code-tailnet-launch/launch.sock"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$serve_start"; then
        echo "T3 Tailscale Serve start is missing: $expected" >&2
        exit 1
      fi
    done
    for expected in \
      ${lib.escapeShellArg "'--set-path=/launch' off"} \
      ${lib.escapeShellArg "'--set-path=/' off"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$serve_stop"; then
        echo "T3 Tailscale Serve stop is missing: $expected" >&2
        exit 1
      fi
    done

    for expected in \
      ${lib.escapeShellArg "must run as root"} \
      ${lib.escapeShellArg "marker=/var/lib/t3code-tailnet-ingress/onboarded-v1"} \
      ${lib.escapeShellArg "systemctl stop \"$serve_unit\""} \
      ${lib.escapeShellArg "wait --timeout=2m"} \
      ${lib.escapeShellArg "CertDomains"} \
      ${lib.escapeShellArg "install -m 0600 /dev/null \"$marker\""} \
      ${lib.escapeShellArg "serve status"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$onboard"; then
        echo "T3 tailnet onboarding helper is missing: $expected" >&2
        exit 1
      fi
    done

    for candidate in "$serve_start" "$serve_stop" "$onboard"; do
      for forbidden in \
        ${lib.escapeShellArg "funnel"} \
        ${lib.escapeShellArg "serve reset"} \
        ${lib.escapeShellArg "0.0.0.0"} \
        ${lib.escapeShellArg "--auth-key"} \
        ${lib.escapeShellArg "--ssh"} \
        ${lib.escapeShellArg "advertise-routes"} \
        ${lib.escapeShellArg "exit-node"}; do
        if ${pkgs.gnugrep}/bin/grep -Fqi -- "$forbidden" "$candidate"; then
          echo "T3 Tailscale ingress contains forbidden text: $forbidden" >&2
          exit 1
        fi
      done
    done

    touch "$out"
  '';

  t3-tailnet-launch-tests = pkgs.runCommand "t3-tailnet-launch-tests" { } ''
    export PYTHONDONTWRITEBYTECODE=1
    export T3_TAILNET_BROKER=${lib.escapeShellArg (toString t3TailnetBrokerTestSource)}
    ${lib.getExe pkgs.python3} -B ${lib.escapeShellArg (toString t3TailnetLaunchTestSource)}
    touch "$out"
  '';

  t3-activity-tests = pkgs.runCommand "t3-activity-tests" { } ''
    export PYTHONDONTWRITEBYTECODE=1
    export T3_ACTIVITY_BRIDGE=${../hosts/orion/t3-activity-bridge.py}
    export T3_SQLITE_EVENT_EXPORTER=${../hosts/orion/t3-sqlite-event-export.py}
    ${lib.getExe pkgs.python3} -B ${./t3-activity-bridge-test.py}
    ${lib.getExe pkgs.python3} -B ${./t3-sqlite-event-export-test.py}
    touch "$out"
  '';

  assertion-contracts = pkgs.runCommand "assertion-contracts" { } ''
    ${
      if lib.all (result: result) assertionResults then
        ""
      else
        throw "At least one invalid composition was not rejected by its owning assertion."
    }
    touch "$out"
  '';

  desktop-theme-contract = pkgs.runCommand "desktop-theme-contract" { } ''
    ${
      if desktopThemeFailures == [ ] then
        ""
      else
        throw "Desktop theme contracts failed: ${lib.concatStringsSep ", " desktopThemeFailures}"
    }

    touch "$out"
  '';

  desktop-matrix-contract =
    if !hasTorvaldsDesktopMatrix then
      pkgs.runCommand "desktop-matrix-disabled-contract" { } ''
        ${
          if
            torvalds.config.programs.niri.enable
            && torvaldsHome.programs.noctalia.enable
            && !(torvalds.config.programs.hyprland.enable or false)
            && !(torvalds.config.programs.dux-shell.enable or false)
            && !(torvaldsHome.nixconf.desktopMatrix.enable or false)
          then
            ""
          else
            throw "Torvalds must keep Niri/Noctalia while the desktop matrix is disabled."
        }
        touch "$out"
      ''
    else
      pkgs.runCommand "desktop-matrix-contract"
        {
          nativeBuildInputs = [
            pkgs.desktop-file-utils
            pkgs.lua5_4
          ];
        }
        ''
          ${
            if desktopMatrixFailures == [ ] then
              ""
            else
              throw "Desktop matrix contracts failed: ${lib.concatStringsSep ", " desktopMatrixFailures}"
          }

          desktops=${lib.escapeShellArg "${torvaldsDesktopMatrix.services.displayManager.sessionData.desktops}/share/wayland-sessions"}
          set -- "$desktops"/*.desktop
          if test "$#" -ne 4; then
            echo "desktop matrix did not materialize exactly four session files" >&2
            exit 1
          fi
          matrix_sessions=${lib.escapeShellArg (toString desktopMatrixSessionPackage)}
          if test -d "$matrix_sessions/share/xsessions" \
            && ${pkgs.findutils}/bin/find "$matrix_sessions/share/xsessions" -type f -name '*.desktop' -print -quit \
              | ${pkgs.gnugrep}/bin/grep -q .; then
            echo "desktop matrix materialized an unexpected X11 session" >&2
            exit 1
          fi

          ${lib.concatMapStringsSep "\n" (
            id:
            let
              metadata = desktopMatrixSessionMetadata.${id};
              expected = expectedDesktopMatrixSessions.${id};
              expectedDesktop = pkgs.writeText "expected-${id}.desktop" metadata.desktopEntry;
            in
            ''
              desktop="$desktops/${id}.desktop"
              test -f "$desktop"
              desktop-file-validate "$desktop"
              ${pkgs.diffutils}/bin/cmp ${lib.escapeShellArg (toString expectedDesktop)} "$desktop"

              launcher=${lib.escapeShellArg (toString metadata.launcher)}
              test -x "$launcher"
              test -x ${lib.escapeShellArg expected.command}
              ${pkgs.gnugrep}/bin/grep -Fqx -- \
                ${lib.escapeShellArg "export NIXCONF_DESKTOP_SHELL=${expected.shell}"} "$launcher"
              ${pkgs.gnugrep}/bin/grep -Fqx -- \
                ${lib.escapeShellArg "exec ${expected.command}"} "$launcher"
            ''
          ) desktopMatrixSessionIds}

          selected=${lib.escapeShellArg selectedDesktopShell}
          maintained=${lib.escapeShellArg maintainedDesktopShell}
          action=${lib.escapeShellArg desktopShellAction}
          hyprland=${lib.escapeShellArg (toString desktopMatrixHyprlandConfigFile)}

          for executable in \
            ${lib.escapeShellArg desktopMatrixNoctalia} \
            ${lib.escapeShellArg desktopMatrixDms}; do
            test -x "$executable"
          done

          for helper in "$selected" "$maintained" "$action"; do
            test -x "$helper"
            ${pkgs.gnugrep}/bin/grep -Fq -- \
              ${lib.escapeShellArg "NIXCONF_DESKTOP_SHELL:?matrix session did not select a desktop shell"} \
              "$helper"
          done

          for expected in \
            ${lib.escapeShellArg (lib.getExe desktopMatrixHome.programs.noctalia.package)} \
            ${lib.escapeShellArg (lib.getExe torvaldsDesktopMatrix.programs.dux-shell.package)} \
            ${lib.escapeShellArg "DMS_DISABLE_MATUGEN=1"} \
            ${lib.escapeShellArg " run"}; do
            ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$selected"
          done
          if ${pkgs.gnugrep}/bin/grep -Fq -- \
            ${lib.escapeShellArg "apply-noctalia-community-themes"} "$selected"; then
            echo "desktop shell liveness is coupled to Noctalia maintenance" >&2
            exit 1
          fi

          ${pkgs.gnugrep}/bin/grep -Fq -- \
            ${lib.escapeShellArg "apply-noctalia-community-themes"} "$maintained"
          ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg "dms)"} "$maintained"
          ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg "exit 0"} "$maintained"

          for expected in \
            ${lib.escapeShellArg "msg panel-toggle launcher"} \
            ${lib.escapeShellArg "msg panel-toggle control-center"} \
            ${lib.escapeShellArg "msg settings-toggle"} \
            ${lib.escapeShellArg "msg session lock"} \
            ${lib.escapeShellArg "msg session lock-and-suspend"} \
            ${lib.escapeShellArg "msg window-switcher"} \
            ${lib.escapeShellArg "ipc call spotlight toggle"} \
            ${lib.escapeShellArg "ipc call control-center toggle"} \
            ${lib.escapeShellArg "ipc call settings focusOrToggle"} \
            ${lib.escapeShellArg "ipc call lock lock"} \
            ${lib.escapeShellArg "ipc call powermenu toggle"} \
            ${lib.escapeShellArg "ipc call hypr toggleOverview"}; do
            ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$action"
          done

          ${pkgs.lua5_4}/bin/luac -p "$hyprland"
          if ${pkgs.gnugrep}/bin/grep -Fq -- \
            ${lib.escapeShellArg "${desktopMatrixDms} setup"} \
            "$selected" "$maintained" "$action" "$hyprland"; then
            echo "desktop matrix runs the stateful DMS setup assistant" >&2
            exit 1
          fi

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

    verify_receipt_hook() {
      candidate="$1"
      ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg (toString communityCacheInspector)} "$candidate" || return 1
      ${pkgs.gnugrep}/bin/grep -Fq -- '--frontier' "$candidate" || return 1
      ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg applyReceiptStagedPath} "$candidate" || return 1
      ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg applyReceiptFinalPath} "$candidate" || return 1
      ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg themeBootstrapStatusPath} "$candidate" || return 1
      ${pkgs.gnugrep}/bin/grep -Fq -- ${lib.escapeShellArg ''${lib.getExe' pkgs.coreutils "mv"} -f -T -- "$publish" "$final"''} "$candidate" || return 1
    }
    verify_receipt_hook ${lib.escapeShellArg applyReceiptTemplate.post_hook}

    cp ${lib.escapeShellArg applyReceiptTemplate.post_hook} broken-receipt-hook
    ${pkgs.gnused}/bin/sed -i '/--frontier/d' broken-receipt-hook
    if verify_receipt_hook broken-receipt-hook; then
      echo "receipt hook fixture accepted a missing cache frontier" >&2
      exit 1
    fi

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
