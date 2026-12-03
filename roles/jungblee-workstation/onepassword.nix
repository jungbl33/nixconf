{
  config,
  lib,
  pkgs,
  ...
}:
let
  userName = "jungblee";
  ownerHome = config.home-manager.users.${userName};
  ownerHomeDirectory = ownerHome.home.homeDirectory;
  onePassword = lib.getExe config.programs._1password-gui.package;
  # Do not place pkgs._1password-cli in runtimeInputs: workstations must invoke
  # NixOS's setgid /run/wrappers/bin/op from PATH for desktop app integration.
  hostSetupOnePassword = pkgs.writeShellApplication {
    name = "host-setup-onepassword";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
      pkgs.openssh
      pkgs.procps
    ];
    runtimeEnv = {
      EXPECTED_SIGNING_KEY = ownerHome.programs.jujutsu.settings.signing.key;
      ONEPASSWORD_GUI = onePassword;
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-onepassword.sh;
  };
in
{
  # Use the native NixOS modules: the CLI module supplies the setgid `op`
  # wrapper required by 1Password's Linux app-integration protocol, while the
  # GUI module supplies its browser-support wrapper and the owner's Polkit
  # policy.
  programs._1password.enable = true;
  programs._1password-gui = {
    enable = true;
    polkitPolicyOwners = [ userName ];
  };

  # niri-nix enables GNOME Keyring by default, which otherwise also enables a
  # competing GCR SSH agent. Keep the secret portal while selecting exactly one
  # SSH signing provider for Jungblee's workstation role.
  services.gnome.gcr-ssh-agent.enable = false;

  home-manager.users.${userName} = {
    home.packages = [ hostSetupOnePassword ];

    wayland.windowManager.niri.settings = {
      # Scope local desktop integration to processes launched by Niri. SSH logins
      # retain sshd's forwarded socket instead of being redirected to an absent
      # local desktop app.
      environment = {
        SSH_AUTH_SOCK = "${ownerHomeDirectory}/.1password/agent.sock";
        OP_BIOMETRIC_UNLOCK_ENABLED = "true";
      };

      # Niri owns the graphical lifecycle. The application's own Start at login
      # preference must remain disabled so there is only one startup writer.
      spawn-at-startup = [
        [
          onePassword
          "--silent"
        ]
      ];
    };
  };
}
