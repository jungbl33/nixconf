{
  config,
  lib,
  pkgs,
  ...
}:
let
  osc = lib.getExe pkgs.osc;
in
{
  # Orion has no dynamic theme provider, so Home Manager owns the complete
  # static Starship configuration for this host.
  programs.starship.settings = import ../../users/jungblee/home/prompt-policy.nix {
    inherit lib pkgs;
  };

  # Orion provides Zed's remote settings without installing a graphical
  # client. The Torvalds client installs and manages its remote server.
  programs.zed-editor.package = null;

  # Orion keeps `ob sync --path … --continuous` in tmux across SSH logouts. A
  # runtime-directory socket disappears with the last login session, so retain
  # tmux's private, permission-protected socket below /tmp on this host only.
  programs.tmux.secureSocket = false;

  # Helix's built-in termcode provider can write OSC 52 but cannot read it.
  # The explicit provider makes Space-y and Space-p bidirectional through the
  # local Ghostty session; clipboard reads still require Ghostty approval.
  programs.helix.settings.editor."clipboard-provider".custom = {
    yank = {
      command = osc;
      args = [ "paste" ];
    };
    paste = {
      command = osc;
      args = [ "copy" ];
    };
  };

  # Nix owns the runtimes; npm owns the optional Obsidian Headless CLI.
  home = {
    packages = [
      pkgs.nodejs_22
      pkgs.osc
    ];
    sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];
  };
}
