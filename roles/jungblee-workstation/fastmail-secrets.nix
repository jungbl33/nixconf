{
  agenixNixosModule ? null,
  userName,
  enrollment ? null,
}@args:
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
        inherit notifyFile mailFile;
        notifyRecipients = rules."fastmail-jmap-notify.age".publicKeys;
        mailRecipients = rules."fastmail-jmap-mail.age".publicKeys;
      }
    else
      null;
  effectiveEnrollment = if args ? enrollment then args.enrollment else autoEnrollment;
  hostEnrolled = effectiveEnrollment != null && builtins.elem hostName effectiveEnrollment.hosts;
  mkSecret = file: {
    inherit file;
    owner = userName;
    group = config.users.users.${userName}.group;
    mode = "0400";
  };
  hasIndependentRecovery =
    hosts: recipients:
    builtins.length (lib.unique (builtins.filter (lib.hasPrefix "age1") recipients))
    > builtins.length hosts;
  hostSetupFastmail = pkgs.writeShellApplication {
    name = "host-setup-fastmail";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      HOST_NAME = hostName;
      HOST_ENROLLED = lib.boolToString (builtins.elem hostName (builtins.attrNames enrollmentData.hosts));
      NOTIFY_SECRET_PATH = "/run/agenix/fastmail-jmap-notify";
      MAIL_SECRET_PATH = "/run/agenix/fastmail-jmap-mail";
      DEFAULT_FLAKE_DIR = "/home/${userName}/nixconf";
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-fastmail.sh;
  };
in
{
  imports = lib.optional (agenixNixosModule != null) agenixNixosModule;

  # Ensure age-keygen is available on workstations even when tailscale-https is absent.
  environment.systemPackages = [
    pkgs.age
    hostSetupFastmail
  ];

  systemd.tmpfiles.rules = [
    "d /etc/age 0700 root root -"
  ];

  age = {
    # Yield to host/profile identity configuration when both are composed.
    identityPaths = lib.mkDefault [ "/etc/age/host.key" ];
    secrets = lib.optionalAttrs hostEnrolled {
      fastmail-jmap-notify = mkSecret effectiveEnrollment.notifyFile;
      fastmail-jmap-mail = mkSecret effectiveEnrollment.mailFile;
    };
  };

  assertions = [
    {
      assertion =
        effectiveEnrollment == null
        || (
          hasIndependentRecovery effectiveEnrollment.hosts effectiveEnrollment.notifyRecipients
          && hasIndependentRecovery effectiveEnrollment.hosts effectiveEnrollment.mailRecipients
        );
      message = "Fastmail JMAP agenix enrollment requires an independent administrator age recovery recipient in addition to enrolled host keys.";
    }
  ];
}
