{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  neumannHome = neumann.config.home-manager.users.jungblee;
  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  turingHome = turing.config.home-manager.users.jungblee;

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

  hasExactPackage =
    expected: packages: lib.any (candidate: (candidate.outPath or null) == expected.outPath) packages;

in
{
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

}
