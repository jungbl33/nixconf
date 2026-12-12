{
  agenixNixosModule,
  userName,
  enrollmentData ? import ./fastmail-enrollment.nix,
  rules ? import ./fastmail-agenix-rules.nix,
  notifyFile ? ./fastmail-jmap-notify.age,
  mailFile ? ./fastmail-jmap-mail.age,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  policy = import ./fastmail-policy.nix;
  hostName = config.networking.hostName;
  hasNotifyFile = builtins.pathExists notifyFile;
  hasMailFile = builtins.pathExists mailFile;
  hostNames = builtins.attrNames enrollmentData.hosts;
  notifyRecipients = rules."fastmail-jmap-notify.age".publicKeys or [ ];
  mailRecipients = rules."fastmail-jmap-mail.age".publicKeys or [ ];
  hostEnrolled = hasNotifyFile && hasMailFile && builtins.elem hostName hostNames;
  mkSecret = file: {
    inherit file;
    owner = userName;
    group = config.users.users.${userName}.group;
    mode = "0400";
  };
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
      FASTMAIL_POLICY_NIX = "${./fastmail-policy.nix}";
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
    fastmail-jmap-notify = mkSecret notifyFile;
    fastmail-jmap-mail = mkSecret mailFile;
  };

  assertions = [
    {
      assertion = config.age.identityPaths != [ ];
      message = "Fastmail JMAP agenix secrets require a host age identity path (profiles/tailscale-https.nix).";
    }
    {
      assertion = hasNotifyFile == hasMailFile;
      message = "Fastmail JMAP agenix enrollment requires both fastmail-jmap-notify.age and fastmail-jmap-mail.age (found only one).";
    }
    {
      assertion =
        policy.validRecipients enrollmentData notifyRecipients
        && policy.validRecipients enrollmentData mailRecipients;
      message = "Fastmail JMAP agenix enrollment requires every enrolled host key plus an independent administrator age recovery recipient (all recipients must be age1 public keys).";
    }
  ];
}
