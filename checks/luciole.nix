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

  hasExactPackage =
    expected: packages:
    expected != null && lib.any (candidate: (candidate.outPath or null) == expected.outPath) packages;

  chooserFloats =
    rules: appId:
    let
      matches =
        rule:
        let
          props = rule.match._props or { };
        in
        builtins.match ".*(${props.app-id or ".*"}).*" appId != null
        && builtins.match ".*(${props.title or ".*"}).*" "" != null;
    in
    lib.foldl' (
      floating: rule: if rule ? open-floating && matches rule then rule.open-floating else floating
    ) false rules;

  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  torvaldsLuciole = torvaldsHome.programs.luciole.package or null;

  failures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        sysCfg = host.config;
        home = sysCfg.home-manager.users.jungblee;
        luciolePkg = home.programs.luciole.package or null;
        portal = sysCfg.xdg.portal.config.niri or { };
        niriSettings = home.wayland.windowManager.niri.settings or { };
        modESpawn = (niriSettings.binds."Mod+E" or { }).spawn or [ ];
        rules = niriSettings.window-rule or [ ];
        template = home.programs.noctalia.settings.theme.templates.user.nix_luciole or { };
        directoryApps = home.xdg.mimeApps.defaultApplications."inode/directory" or [ ];
      in
      lib.optional (!(home.programs.luciole.enable or false)) "${name}:luciole-disabled"
      ++ lib.optional (luciolePkg == null) "${name}:luciole-package-missing"
      ++ lib.optional (
        luciolePkg != null && torvaldsLuciole != null && luciolePkg.outPath != torvaldsLuciole.outPath
      ) "${name}:luciole-package-diverges-from-torvalds"
      ++ lib.optional (sysCfg.programs.niri.useNautilus or false) "${name}:niri-useNautilus-enabled"
      ++ lib.optional (
        !hasExactPackage luciolePkg (sysCfg.xdg.portal.extraPortals or [ ])
      ) "${name}:luciole-portal-package-missing"
      ++ lib.optional (
        (portal."org.freedesktop.impl.portal.FileChooser" or null) != "luciole;gtk"
      ) "${name}:luciole-filechooser-route-invalid"
      ++ lib.optional (
        luciolePkg == null || modESpawn != [ (lib.getExe luciolePkg) ]
      ) "${name}:luciole-mod-e-binding-invalid"
      ++ lib.optional (
        directoryApps != [ "dev.noctalia.luciole.desktop" ]
      ) "${name}:luciole-mime-directory-invalid"
      ++ lib.optional (
        !(chooserFloats rules "dev.noctalia.luciole-chooser")
        || lib.any (chooserFloats rules) [
          "dev.noctalia.luciole"
          "other.dev.noctalia.luciole-chooser"
          "dev.noctalia.luciole-chooser-preview"
          "devXnoctalia.luciole-chooser"
          "dev.noctaliaXluciole-chooser"
        ]
      ) "${name}:luciole-chooser-floating-rule-invalid"
      ++ lib.optional (
        !(
          (template.enabled or false)
          && (template.output_path or null) == "${home.xdg.configHome}/luciole/colors.toml"
        )
      ) "${name}:luciole-noctalia-template-invalid"
    ) workstations
  );

  validatedConfig = torvaldsHome.xdg.configFile."luciole/config.toml".source;
in
{
  luciole-contract =
    if failures != [ ] then
      throw "Luciole contract failed: ${lib.concatStringsSep ", " failures}"
    else
      pkgs.runCommand "luciole-contract" { } ''
        ${lib.getExe pkgs.python3} - ${lib.escapeShellArg "${validatedConfig}"} ${lib.escapeShellArg "${torvaldsLuciole}/share"} <<'PY'
        import configparser
        from pathlib import Path
        import sys
        import tomllib

        config, share = map(Path, sys.argv[1:])
        with config.open("rb") as stream:
            assert tomllib.load(stream)["browser"]["color_scheme"] == "auto", config

        def section(file, name):
            parser = configparser.ConfigParser(interpolation=None)
            parser.optionxform = str
            with (share / file).open() as stream:
                parser.read_file(stream)
            return parser[name]

        portal = section("xdg-desktop-portal/portals/luciole.portal", "portal")
        assert "org.freedesktop.impl.portal.FileChooser" in portal["Interfaces"].split(";")
        assert portal["DBusName"] == "org.freedesktop.impl.portal.desktop.luciole"
        for service, bus_name in (
            (portal["DBusName"], portal["DBusName"]),
            ("dev.noctalia.luciole.FileManager1", "org.freedesktop.FileManager1"),
        ):
            entry = section(f"dbus-1/services/{service}.service", "D-BUS Service")
            assert entry["Name"] == bus_name and entry["Exec"].strip(), service

        desktop = section("applications/dev.noctalia.luciole.desktop", "Desktop Entry")
        assert desktop["Type"] == "Application" and desktop["Exec"].strip()
        assert "inode/directory" in desktop["MimeType"].split(";")
        PY

        touch "$out"
      '';
}
