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

  isLucioleChooserFloatingRule =
    rule:
    ((rule.match._props.app-id or null) == "^dev\\.noctalia\\.luciole-chooser$")
    && (rule.open-floating or false);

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
        !lib.any isLucioleChooserFloatingRule rules
      ) "${name}:luciole-chooser-floating-rule-missing"
      ++ lib.optional (
        !(
          (template.enabled or false)
          && (template.output_path or null) == "${home.xdg.configHome}/luciole/colors.toml"
        )
      ) "${name}:luciole-noctalia-template-invalid"
    ) workstations
  );

  torvaldsHome = torvalds.config.home-manager.users.jungblee;
  torvaldsLuciole = torvaldsHome.programs.luciole.package;
  validatedConfig = torvaldsHome.xdg.configFile."luciole/config.toml".source;
in
{
  luciole-contract = pkgs.runCommand "luciole-contract" { } ''
    ${
      if failures == [ ] then
        ""
      else
        throw "Luciole contract failed: ${lib.concatStringsSep ", " failures}"
    }

    test -s ${lib.escapeShellArg "${validatedConfig}"}
    ${pkgs.gnugrep}/bin/grep -Fq 'color_scheme = "auto"' ${lib.escapeShellArg "${validatedConfig}"}

    portal_file=${lib.escapeShellArg "${torvaldsLuciole}/share/xdg-desktop-portal/portals/luciole.portal"}
    test -s "$portal_file"
    ${pkgs.gnugrep}/bin/grep -Fq 'org.freedesktop.impl.portal.FileChooser' "$portal_file"

    test -s ${lib.escapeShellArg "${torvaldsLuciole}/share/dbus-1/services/org.freedesktop.impl.portal.desktop.luciole.service"}
    test -s ${lib.escapeShellArg "${torvaldsLuciole}/share/dbus-1/services/dev.noctalia.luciole.FileManager1.service"}
    test -s ${lib.escapeShellArg "${torvaldsLuciole}/share/applications/dev.noctalia.luciole.desktop"}

    touch "$out"
  '';
}
