{
  config,
  lib,
  pkgs,
  ...
}:
let
  userName = "jungblee";
  hostSetupFingerprint = pkgs.writeShellApplication {
    name = "host-setup-fingerprint";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.fprintd
    ];
    runtimeEnv = {
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-fingerprint.sh;
  };

  # This host security capability consumes the Noctalia lockscreen supplied by
  # Jungblee's workstation role, but Torvalds remains its composition authority.
  # Noctalia consumes fprintd directly so password and fingerprint remain
  # parallel choices. PAM paths stay password-only to avoid serial timeouts
  # and competing ownership of the sensor.
  passwordOnlyPamServices = [
    "chfn"
    "chpasswd"
    "chsh"
    "greetd"
    "groupadd"
    "groupdel"
    "groupmems"
    "groupmod"
    "login"
    "other"
    "passwd"
    "runuser"
    "runuser-l"
    "su"
    "sudo"
    "swaylock"
    "systemd-run0"
    "systemd-user"
    "useradd"
    "userdel"
    "usermod"
    "vlock"
  ];

  allowedFingerprintPamServices = [ "polkit-1" ];

  # The explicit list above avoids a module fixed-point dependency. This
  # derived postcondition makes a newly enabled PAM service fail evaluation
  # instead of silently broadening biometric authority.
  fingerprintPamServices = builtins.filter (
    name:
    let
      service = config.security.pam.services.${name};
    in
    service.enable && service.fprintAuth
  ) (builtins.attrNames config.security.pam.services);
in
{
  services.fprintd.enable = true;

  environment.systemPackages = [ hostSetupFingerprint ];

  security.pam.services =
    (lib.genAttrs passwordOnlyPamServices (_: {
      fprintAuth = false;
    }))
    // {
      polkit-1.fprintAuth = true;
    };
  hjem.users.${userName}.programs.noctalia.settings.lockscreen.fingerprint = true;

  assertions = [
    {
      assertion = fingerprintPamServices == allowedFingerprintPamServices;

      message = ''
        Only polkit may use PAM fingerprint authentication.
        Noctalia uses fprintd directly; login, sudo, su, and remote
        administration must remain password- or key-authenticated.
      '';
    }
  ];
}
