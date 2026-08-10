{ config, lib, ... }:
let
  hasKeyedAdministrator = lib.any (
    user:
    (user.isNormalUser or false)
    && lib.elem "wheel" (user.extraGroups or [ ])
    && (
      (user.openssh.authorizedKeys.keys or [ ]) != [ ]
      || (user.openssh.authorizedKeys.keyFiles or [ ]) != [ ]
    )
  ) (lib.attrValues config.users.users);
in
{
  assertions = [
    {
      assertion = hasKeyedAdministrator;
      message = "Key-only SSH requires a normal wheel user with a declared authorized key.";
    }
  ];

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
}
