{ cursor }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  greeterUser = config.services.greetd.settings.default_session.user or null;
  greeterAccount = if greeterUser == null then { } else config.users.users.${greeterUser} or { };
  pamGnomeKeyringModule = "${pkgs.gnome-keyring}/lib/security/pam_gnome_keyring.so";
  pamGnomeKeyringPath = builtins.unsafeDiscardStringContext pamGnomeKeyringModule;
  greetdRules = config.security.pam.services.greetd.rules;
  greetdPamText = builtins.unsafeDiscardStringContext config.security.pam.services.greetd.text;
in
{
  # The greeter is an unauthenticated process. It must never inherit the
  # privileges of a normal login account.
  assertions = [
    {
      assertion =
        greeterUser != null
        && greeterUser != ""
        && greeterUser != "root"
        && builtins.hasAttr greeterUser config.users.users
        && (greeterAccount.isSystemUser or false)
        && !(greeterAccount.isNormalUser or false);
      message = "Noctalia Greeter must run as an existing, non-root system user.";
    }
    {
      assertion =
        lib.hasInfix "auth optional ${pamGnomeKeyringPath}" greetdPamText
        && lib.hasInfix "session optional ${pamGnomeKeyringPath} auto_start" greetdPamText
        && (greetdRules.auth.gnome_keyring.order > greetdRules.auth.login.order)
        && (greetdRules.password.gnome_keyring.order > greetdRules.password.login.order)
        && (greetdRules.session.gnome_keyring.order > greetdRules.session.login.order);
      message = "greetd PAM must wire pam_gnome_keyring.so after login so login unlocks the GNOME Keyring without re-enabling double yescrypt on login PAM.";
    }
  ];

  services.displayManager.noctalia-greeter = {
    enable = true;
    package = pkgs.noctalia-greeter;
    greeter-args = "--session niri";

    settings = {
      appearance.scheme = "Synced";
      output.scale = 1;

      cursor = {
        theme = cursor.name;
        size = cursor.size;
        path = "${pkgs.maplestory-cursor}/share/icons";
      };
    };
  };

  # This trust decision belongs to the concrete capability that consumes the
  # cache, rather than to a repository-wide registry.
  nix.settings = {
    extra-substituters = [ "https://noctalia.cachix.org" ];
    extra-trusted-public-keys = [
      "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
    ];
    trusted-substituters = [ "https://noctalia.cachix.org" ];
  };

  # Noctalia Greeter is a graphical Wayland greeter on VT1 (while bootvine owns
  # tty12), so NixOS greetd's default Type=idle only adds a 5s stall waiting for
  # background startup jobs to finish.
  systemd.services.greetd.serviceConfig.Type = lib.mkForce "simple";

  # NixOS's greetd module sets `useDefaultRules = false` and delegates to
  # `login`, which causes `security.pam.services.greetd.enableGnomeKeyring` to
  # be silently ignored. Because `login` disables gnome-keyring to avoid double
  # yescrypt on Noctalia's lockscreen, wire `pam_gnome_keyring.so` directly
  # after `login` (relative order) so initial login unlocks the login keyring.
  security.pam.services.greetd.rules = {
    auth.gnome_keyring = {
      order = greetdRules.auth.login.order + 100;
      control = "optional";
      modulePath = pamGnomeKeyringModule;
    };
    password.gnome_keyring = {
      order = greetdRules.password.login.order + 100;
      control = "optional";
      modulePath = pamGnomeKeyringModule;
      settings.use_authtok = true;
    };
    session.gnome_keyring = {
      order = greetdRules.session.login.order + 100;
      control = "optional";
      modulePath = pamGnomeKeyringModule;
      settings.auto_start = true;
    };
  };
}
