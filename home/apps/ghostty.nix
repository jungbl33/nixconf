{
  config,
  lib,
  pkgs,
  ...
}:
let
  noctaliaTemplateDirectory = "${config.programs.noctalia.package}/share/noctalia/assets/templates";
  ghosttyService = "app-com.mitchellh.ghostty.service";
  reloadGhostty = pkgs.writeShellScript "reload-ghostty-theme" ''
    ${lib.getExe' pkgs.systemd "systemctl"} --user reload ${ghosttyService} || true
  '';
in
{
  # Start Nushell directly for upstream shell integration and preserve its Home environment.
  programs.nushell.loadSessionVariables = true;
  programs.ghostty = {
    enable = true;
    package = pkgs.ghostty;
    systemd.enable = true;

    installBatSyntax = false;

    settings = {
      command = lib.getExe pkgs.nushell;
      shell-integration-features = "ssh-env,ssh-terminfo";

      theme = "noctalia";
      # Helix and other TUIs paint explicit cell backgrounds too.
      background-opacity-cells = true;

      # Remote OSC 52 writes are allowed; reads require an explicit prompt.
      # This is the terminal-side half of Orion's Helix clipboard provider.
      clipboard-read = "ask";
      clipboard-write = "allow";
      quit-after-last-window-closed = false;

      window-padding-x = 12;
      window-padding-y = 12;
      window-padding-balance = true;
    };
  };

  xdg.configFile = {
    "systemd/user/${ghosttyService}.d/50-nixconf-session.conf".text = ''
      [Unit]
      After=graphical-session.target
      PartOf=graphical-session.target

      [Service]
      Environment="SSH_AUTH_SOCK=${config.home.homeDirectory}/.1password/agent.sock"
      Environment="OP_BIOMETRIC_UNLOCK_ENABLED=true"
      Environment="STARSHIP_CONFIG=${config.programs.starship.configPath}"
    '';

    "systemd/user/graphical-session.target.wants/${ghosttyService}".source =
      "${config.programs.ghostty.package}/share/systemd/user/${ghosttyService}";
  };

  # Ghostty 1.4 washes out translucent Dawn backgrounds on Torvalds.
  # Niri applies ordinary window opacity while Ghostty keeps this opaque.
  stylix.opacity.terminal = 1.0;
  stylix.targets.ghostty = {
    enable = true;
    colors.enable = false;
  };

  # Keep syntax registration without claiming Bat's mutable root config.
  programs.bat.syntaxes.ghostty = {
    src = config.programs.ghostty.package;
    file = "share/bat/syntaxes/ghostty.sublime-syntax";
  };
  programs.noctalia.settings.theme.templates.user.nix_ghostty = {
    enabled = true;
    input_path = "${noctaliaTemplateDirectory}/ghostty/ghostty";
    output_path = "${config.xdg.configHome}/ghostty/themes/noctalia";
    post_hook = toString reloadGhostty;
    index = 200;
  };
}
