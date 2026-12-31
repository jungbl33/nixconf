{
  config,
  lib,
  pkgs,
  ...
}:
let
  userName = "jungblee";
  ownerHjem = config.hjem.users.${userName};
  ownerHomeDirectory = ownerHjem.directory;
  onePassword = lib.getExe config.programs._1password-gui.package;
  signingKey = (builtins.fromTOML (builtins.readFile ../../home/apps/jj-signing.toml)).signing.key;
  # Do not place pkgs._1password-cli in runtimeInputs: workstations must invoke
  # NixOS's setgid /run/wrappers/bin/op from PATH for desktop app integration.
  hostSetupOnePassword = pkgs.writeShellApplication {
    name = "host-setup-onepassword";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.openssh
      pkgs.procps
    ];
    runtimeEnv = {
      EXPECTED_SIGNING_KEY = signingKey;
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

  # GNOME Keyring enables a competing GCR SSH agent by default. Keep the secret
  # portal while selecting exactly one SSH signing provider for Jungblee's
  # workstation role.
  services.gnome.gcr-ssh-agent.enable = false;

  hjem.users.${userName} = {
    packages = [ hostSetupOnePassword ];

    # Inject 1Password agent env into Ghostty's systemd user service here rather
    # than in ghostty.nix so ghostty.nix remains persona-neutral.
    xdg.config.files."systemd/user/app-com.mitchellh.ghostty.service.d/55-onepassword.conf".text = ''
      [Service]
      Environment="SSH_AUTH_SOCK=${ownerHomeDirectory}/.1password/agent.sock"
      Environment="OP_BIOMETRIC_UNLOCK_ENABLED=true"
    '';

    programs.niri = {
      # Scope local desktop integration to processes launched by Niri. SSH logins
      # retain sshd's forwarded socket instead of being redirected to an absent
      # local desktop app.
      environment = {
        SSH_AUTH_SOCK = "${ownerHomeDirectory}/.1password/agent.sock";
        OP_BIOMETRIC_UNLOCK_ENABLED = "true";
      };

      # Niri owns the graphical lifecycle. The application's own Start at login
      # preference must remain disabled so there is only one startup writer.
      spawnAtStartup = [
        [
          onePassword
          "--silent"
        ]
      ];
    };
  };
}
