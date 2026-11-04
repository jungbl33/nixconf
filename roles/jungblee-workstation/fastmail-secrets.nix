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
  ciphertextType = path: if builtins.pathExists path then builtins.readFileType path else null;
  notifyType = ciphertextType notifyFile;
  mailType = ciphertextType mailFile;
  hasPair = notifyType == "regular" && mailType == "regular";
  validRules = policy.validRules enrollmentData rules;
  hostEnrolled = hasPair && validRules && builtins.hasAttr hostName enrollmentData.hosts;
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
      pkgs.util-linux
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
      assertion = hasPair || (notifyType == null && mailType == null);
      message = "Provide fastmail-jmap-notify.age and fastmail-jmap-mail.age together as regular files, or omit both.";
    }
    {
      assertion = validRules;
      message = "Fastmail JMAP agenix enrollment requires every enrolled host key plus an independent administrator age recovery recipient (all recipients must be age1 public keys).";
    }
  ];
}
