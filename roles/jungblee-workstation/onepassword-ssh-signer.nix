{ userName }:
{ config, lib, ... }:
let
  ownerHomeDirectory = config.home-manager.users.${userName}.home.homeDirectory;
  onePassword = lib.getExe config.programs._1password-gui.package;
in
{
  # niri-nix enables GNOME Keyring by default, which otherwise also enables a
  # competing GCR SSH agent. Keep the secret portal while selecting exactly one
  # SSH signing provider for Jungblee's workstation role.
  services.gnome.gcr-ssh-agent.enable = false;

  home-manager.users.${userName}.wayland.windowManager.niri.settings = {
    # Scope the local provider to processes launched by Niri. SSH logins retain
    # sshd's forwarded socket and the shared Home module's forwarding adapter.
    environment.SSH_AUTH_SOCK = "${ownerHomeDirectory}/.1password/agent.sock";

    # Niri owns the graphical lifecycle. The application's own Start at login
    # preference must remain disabled so there is only one startup writer.
    spawn-at-startup = [
      [
        onePassword
        "--silent"
      ]
    ];
  };
}
