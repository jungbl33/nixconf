{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
}:
let
  workstations = {
    inherit
      neumann
      torvalds
      turing
      ;
  };

  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  torvaldsNiriFloatCtlPkgs = builtins.filter (
    pkg: (lib.getName pkg) == "niri-float-ctl"
  ) torvaldsHome.home.packages;
  torvaldsNiriusPkgs = builtins.filter (
    pkg: (pkg.pname or null) == "nirius"
  ) torvaldsHome.home.packages;
  torvaldsNiriFloatCtl = builtins.head torvaldsNiriFloatCtlPkgs;
  torvaldsNirius = builtins.head torvaldsNiriusPkgs;

  workstationFailures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        sysCfg = host.config;
        home = sysCfg.home-manager.users.jungblee;
        sysNiri = sysCfg.programs.niri.package;
        hmNiri = home.wayland.windowManager.niri.package;
        portal = sysCfg.xdg.portal.config.niri or { };
        niriFloatCtlPkgs = builtins.filter (pkg: (lib.getName pkg) == "niri-float-ctl") home.home.packages;
        niriusPkgs = builtins.filter (pkg: (pkg.pname or null) == "nirius") home.home.packages;
        startup = home.wayland.windowManager.niri.settings.spawn-at-startup or [ ];
        niriusdExe = if niriusPkgs == [ ] then "" else lib.getExe' (builtins.head niriusPkgs) "niriusd";
        niriusdStartupEntries = builtins.filter (
          entry: entry != [ ] && lib.hasSuffix "/niriusd" (builtins.head entry)
        ) startup;
      in
      lib.optional (!(sysCfg.programs.niri.enable or false)) "${name}-niri-disabled"
      ++ lib.optional (sysNiri.outPath != hmNiri.outPath) "${name}-niri-package-mismatch"
      ++ lib.optional (
        (portal."org.freedesktop.impl.portal.GlobalShortcuts" or null) != "gnome"
      ) "${name}-global-shortcuts-portal-missing"
      ++ lib.optional (builtins.length niriFloatCtlPkgs != 1) "${name}-niri-float-ctl-count-invalid"
      ++ lib.optional (builtins.length niriusPkgs != 1) "${name}-nirius-count-invalid"
      ++ lib.optional (
        builtins.length niriFloatCtlPkgs == 1
        && builtins.length torvaldsNiriFloatCtlPkgs == 1
        && (builtins.head niriFloatCtlPkgs).outPath != torvaldsNiriFloatCtl.outPath
      ) "${name}-niri-float-ctl-package-mismatch"
      ++ lib.optional (
        builtins.length niriusPkgs == 1
        && builtins.length torvaldsNiriusPkgs == 1
        && (builtins.head niriusPkgs).outPath != torvaldsNirius.outPath
      ) "${name}-nirius-package-mismatch"
      ++ lib.optional (
        niriusdExe == "" || niriusdStartupEntries != [ [ niriusdExe ] ]
      ) "${name}-niriusd-startup-invalid"
    ) workstations
  );

  validatedNiriConfigs = lib.mapAttrsToList (
    name: host:
    "${name}=${host.config.home-manager.users.jungblee.xdg.configFile."niri/config.kdl".source}"
  ) workstations;
in
{
  niri-contract =
    if workstationFailures != [ ] then
      throw "Niri contract failed: ${lib.concatStringsSep ", " workstationFailures}"
    else
      pkgs.runCommand "niri-contract"
        {
          nativeBuildInputs = [
            pkgs.gnugrep
            (pkgs.python3.withPackages (ps: [ ps.kdl-py ]))
            torvaldsNirius
          ];
        }
        ''
          python3 - ${lib.escapeShellArgs validatedNiriConfigs} <<'PY'
          import sys
          from pathlib import Path

          import kdl

          def child(parent, name):
              nodes = [node for node in parent.nodes if node.name == name]
              assert len(nodes) == 1, (host, name, nodes)
              return nodes[0]

          def check_spawn(binding, executable, *arguments):
              argv = child(binding, "spawn").args
              assert argv and Path(argv[0]).name == executable and argv[1:] == list(arguments), (
                  host, binding.name, argv, executable, arguments
              )

          for arg in sys.argv[1:]:
              host, path = arg.split("=", 1)
              binds = child(kdl.parse(Path(path).read_text(encoding="utf-8")), "binds")
              mod = child(binds, "Mod")
              assert [node.name for node in mod.nodes] == ["release"], (host, mod)
              child(child(mod, "release"), "toggle-overview")

              mic = child(binds, "Mod+V")
              for phase, mute in (("press", "0"), ("release", "1")):
                  check_spawn(child(mic, phase), "wpctl", "set-mute", "@DEFAULT_AUDIO_SOURCE@", mute)

              for key, action in (
                  ("Mod+Ctrl+I", "float"),
                  ("Mod+Shift+I", "float-hide"),
                  ("Mod+Alt+I", "scratchpad-toggle"),
                  ("Mod+Alt+Shift+I", "scratchpad-hide"),
              ):
                  check_spawn(child(binds, key), "niri-float-ctl", action)
          PY

          nirius scratchpad-toggle --help | grep -Fq -- '--id'
          nirius scratchpad-remove --help | grep -Fq -- '--id'
          nirius scratchpad-hide-all --help >/dev/null
          nirius float-park --help | grep -Fq -- '--home-ws-id'
          nirius float-restore --help | grep -Fq -- '--ws-id'
          nirius list-parked-floats --help >/dev/null

          help_out="$(${lib.escapeShellArg (lib.getExe torvaldsNiriFloatCtl)} --help)"
          for cmd in float float-hide scratchpad-toggle scratchpad-hide; do
            printf '%s\n' "$help_out" | grep -Fq -- "$cmd"
          done

          touch "$out"
        '';
}
