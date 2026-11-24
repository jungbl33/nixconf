{
  config,
  lib,
  ...
}:

let
  stableAgentSocket = "${config.home.homeDirectory}/.ssh/auth_sock";
in
{
  home.file.".ssh/rc".text = ''
    if [ -n "$SSH_AUTH_SOCK" ] && [ -S "$SSH_AUTH_SOCK" ]; then
      umask 077
      ln -sfn -- "$SSH_AUTH_SOCK" "${stableAgentSocket}"
    fi
  '';

  # Establish the forwarded socket before nushell.nix replaces the login shell
  # with Nushell. The explicit order is the private contract between them.
  programs.bash.initExtra = lib.mkOrder 400 ''
    # A local graphical agent must remain untouched. Remote shells follow the
    # forwarded agent from the most recent SSH login instead.
    if [[ -n "''${SSH_CONNECTION-}" && -S "''${SSH_AUTH_SOCK-}" && -S "${stableAgentSocket}" ]]; then
      export SSH_AUTH_SOCK="${stableAgentSocket}"
    fi
  '';
}
