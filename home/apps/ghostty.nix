{
  appearance,
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  ghosttyPackage = pkgs.ghostty;
  ghosttyService = "app-com.mitchellh.ghostty.service";
  reloadGhostty = pkgs.writeShellScript "reload-ghostty-theme" ''
    ${lib.getExe' pkgs.systemd "systemctl"} --user reload ${ghosttyService} || true
  '';
  ghosttyConfig = pkgs.writeText "ghostty-config" ''
    async-backend = epoll
    # Ghostty washes out translucent Dawn backgrounds on Torvalds.
    # Niri applies ordinary window opacity while Ghostty keeps this opaque.
    background-opacity = 1.000000
    # Helix and other TUIs paint explicit cell backgrounds too.
    background-opacity-cells = true
    # Remote OSC 52 writes are allowed; reads require an explicit prompt.
    # This is the terminal-side half of Orion's Helix clipboard provider.
    clipboard-read = ask
    clipboard-write = allow
    command = ${lib.getExe pkgs.nushell}
    font-family = ${appearance.fonts.monospace}
    font-family = ${appearance.fonts.emoji}
    font-size = ${toString appearance.fonts.terminalSize}
    quit-after-last-window-closed = false
    shell-integration-features = ssh-env,ssh-terminfo
    theme = noctalia
    window-padding-balance = true
    window-padding-x = 12
    window-padding-y = 12
  '';
  ghosttyBatSyntax = "${ghosttyPackage}/share/bat/syntaxes/ghostty.sublime-syntax";
in
{
  packages = [ ghosttyPackage ];

  xdg.config.files = {
    "ghostty/config".source = ghosttyConfig;

    "systemd/user/${ghosttyService}".source = "${ghosttyPackage}/share/systemd/user/${ghosttyService}";

    "systemd/user/${ghosttyService}.d/overrides.conf".text = ''
      [Unit]
      X-SwitchMethod=keep-old
      X-Reload-Triggers=${ghosttyConfig}
    '';

    # Persona-neutral session wiring only; 1Password agent env lives in
    # roles/jungblee-workstation/onepassword.nix (55-onepassword.conf).
    "systemd/user/${ghosttyService}.d/50-nixconf-session.conf".text = ''
      [Unit]
      After=graphical-session.target
      PartOf=graphical-session.target

      [Service]
      Environment="STARSHIP_CONFIG=${config.environment.sessionVariables.STARSHIP_CONFIG}"
    '';

    "systemd/user/graphical-session.target.wants/${ghosttyService}".source =
      "${ghosttyPackage}/share/systemd/user/${ghosttyService}";

    # Keep syntax registration without claiming Bat's mutable root config.
    "bat/syntaxes/ghostty.sublime-syntax".source = ghosttyBatSyntax;
  };

  systemd.services.bat-cache-build = {
    description = "Rebuild Bat syntax cache for custom syntaxes";
    wantedBy = [ "default.target" ];
    restartTriggers = [ ghosttyBatSyntax ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${lib.getExe pkgs.bat} cache --build";
    };
  };

  programs.noctalia.settings.theme.templates.user.nix_ghostty = {
    enabled = true;
    input_path = "${noctaliaTemplateDirectory}/ghostty/ghostty";
    output_path = "${config.xdg.config.directory}/ghostty/themes/noctalia";
    post_hook = toString reloadGhostty;
    index = 200;
  };
}
