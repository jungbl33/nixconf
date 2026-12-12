{
  agenixNixosModule,
  userName,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hostName = config.networking.hostName;
  enrollmentData = import ./fastmail-enrollment.nix;
  rules = import ./fastmail-agenix-rules.nix;
  notifyFile = ./fastmail-jmap-notify.age;
  mailFile = ./fastmail-jmap-mail.age;
  autoEnrollment =
    if builtins.pathExists notifyFile && builtins.pathExists mailFile then
      {
        hosts = builtins.attrNames enrollmentData.hosts;
        hostKeys = builtins.attrValues enrollmentData.hosts;
        inherit notifyFile mailFile;
        notifyRecipients = rules."fastmail-jmap-notify.age".publicKeys;
        mailRecipients = rules."fastmail-jmap-mail.age".publicKeys;
      }
    else
      null;
  hostEnrolled = autoEnrollment != null && builtins.elem hostName autoEnrollment.hosts;
  mkSecret = file: {
    inherit file;
    owner = userName;
    group = config.users.users.${userName}.group;
    mode = "0400";
  };
  hasIndependentRecovery =
    hostKeys: recipients:
    let
      ageRecipients = lib.unique (builtins.filter (lib.hasPrefix "age1") recipients);
    in
    builtins.all (k: builtins.isString k && lib.hasPrefix "age1" k) hostKeys
    && builtins.all (k: builtins.elem k ageRecipients) hostKeys
    && builtins.any (k: !(builtins.elem k hostKeys)) ageRecipients;
  hostSetupFastmail = pkgs.writeShellApplication {
    name = "host-setup-fastmail";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      HOST_NAME = hostName;
      HOST_ENROLLED = lib.boolToString hostEnrolled;
      AGE_IDENTITY_PATH =
        if config.age.identityPaths == [ ] then
          "/etc/age/host.key"
        else
          builtins.head config.age.identityPaths;
      NOTIFY_SECRET_PATH = "/run/agenix/fastmail-jmap-notify";
      MAIL_SECRET_PATH = "/run/agenix/fastmail-jmap-mail";
      DEFAULT_FLAKE_DIR = "/home/${userName}/nixconf";
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-fastmail.sh;
  };
in
{
  imports = [ agenixNixosModule ];

  # `pkgs.age`, `/etc/age`, and `age.identityPaths` are owned by
  # profiles/tailscale-https.nix on every workstation.
  environment.systemPackages = [ hostSetupFastmail ];

  age.secrets = lib.optionalAttrs hostEnrolled {
    fastmail-jmap-notify = mkSecret autoEnrollment.notifyFile;
    fastmail-jmap-mail = mkSecret autoEnrollment.mailFile;
  };

  assertions = [
    {
      assertion = config.age.identityPaths != [ ];
      message = "Fastmail JMAP agenix secrets require a host age identity path (profiles/tailscale-https.nix).";
    }
    {
      assertion =
        autoEnrollment == null
        || (
          hasIndependentRecovery autoEnrollment.hostKeys autoEnrollment.notifyRecipients
          && hasIndependentRecovery autoEnrollment.hostKeys autoEnrollment.mailRecipients
        );
      message = "Fastmail JMAP agenix enrollment requires every enrolled host key plus an independent administrator age recovery recipient.";
    }
  ];
}
