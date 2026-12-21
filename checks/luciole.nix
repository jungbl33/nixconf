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
        wkMenu = home.programs.wlr-which-key.settings.menu or [ ];
        appsMenus = builtins.filter (entry: (entry.key or null) == "a") wkMenu;
        appsSubmenu =
          if builtins.length appsMenus == 1 then (builtins.head appsMenus).submenu or [ ] else [ ];
        lucioleEntries = builtins.filter (entry: (entry.key or null) == "f") appsSubmenu;
        lucioleMenuCmd =
          if builtins.length lucioleEntries == 1 then (builtins.head lucioleEntries).cmd or null else null;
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
        luciolePkg == null || lucioleMenuCmd != (lib.getExe luciolePkg)
      ) "${name}:luciole-menu-entry-invalid"
      ++ lib.optional (
        directoryApps != [ "dev.noctalia.luciole.desktop" ]
      ) "${name}:luciole-mime-directory-invalid"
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
        ${lib.getExe pkgs.python3} - \
          ${lib.escapeShellArg "${validatedConfig}"} \
          ${lib.escapeShellArg "${torvaldsLuciole}/share"} \
          ${lib.escapeShellArg (lib.getExe torvaldsLuciole)} <<'PY'
        import configparser
        from pathlib import Path
        import shlex
        import sys
        import tomllib

        config, share, luciole_exe = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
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
        for service, bus_name, expected_flag in (
            (portal["DBusName"], portal["DBusName"], "--file-chooser-service"),
            ("dev.noctalia.luciole.FileManager1", "org.freedesktop.FileManager1", "--file-manager-service"),
        ):
            entry = section(f"dbus-1/services/{service}.service", "D-BUS Service")
            assert entry["Name"] == bus_name, service
            assert shlex.split(entry["Exec"]) == [luciole_exe, expected_flag], (service, entry["Exec"])

        desktop = section("applications/dev.noctalia.luciole.desktop", "Desktop Entry")
        assert desktop["Type"] == "Application"
        desktop_argv = shlex.split(desktop["Exec"])
        assert desktop_argv and desktop_argv[0] in ("luciole", luciole_exe), desktop_argv
        assert "--file-chooser-service" not in desktop_argv and "--file-manager-service" not in desktop_argv
        assert "inode/directory" in desktop["MimeType"].split(";")
        PY

        touch "$out"
      '';
}
