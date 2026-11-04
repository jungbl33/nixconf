{ pkgs, ... }:
{
  home = {
    packages = [ pkgs.tmux ];
    sessionVariables.TMUX_TMPDIR = "\${XDG_RUNTIME_DIR:-\"/run/user/$(id -u)\"}";
  };

  xdg.configFile."tmux/tmux.conf".source = ./tmux.conf;
}
