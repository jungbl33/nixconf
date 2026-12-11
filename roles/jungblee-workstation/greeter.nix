{ cursor }:
{ config, pkgs, ... }:
let
  greeterUser = config.services.greetd.settings.default_session.user or null;
  greeterAccount = if greeterUser == null then { } else config.users.users.${greeterUser} or { };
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
  ];

  services.displayManager.noctalia-greeter = {
    enable = true;
    package = pkgs.noctalia-greeter;
    greeter-args = "--session niri";

    settings = {
      appearance.scheme = "Synced";
      output.scale = 1;

      keyboard = {
        layout = "kr";
        variant = "kr104";
        options = "ctrl:nocaps,shift:both_capslock_cancel";
      };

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

  security.pam.services.greetd.enableGnomeKeyring = true;
}
