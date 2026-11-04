{
  agenixNixosModule,
  userName,
  enrollmentData ? import ./jmap-mail-enrollment.nix,
  rules ? import ./jmap-mail-agenix-rules.nix,
  notifyFile ? ./jmap-mail-notify.age,
  mailFile ? ./jmap-mail.age,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  policy = import ./jmap-mail-policy.nix;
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
  hostSetupJmapMail = pkgs.writeShellApplication {
    name = "host-setup-jmap-mail";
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
      NOTIFY_SECRET_PATH = "/run/agenix/jmap-mail-notify";
      MAIL_SECRET_PATH = "/run/agenix/jmap-mail";
      DEFAULT_FLAKE_DIR = "/home/${userName}/nixconf";
      JMAP_MAIL_POLICY_NIX = "${./jmap-mail-policy.nix}";
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-jmap-mail.sh;
  };
in
{
  imports = [ agenixNixosModule ];

  # `pkgs.age`, `/etc/age`, and `age.identityPaths` are owned by
  # profiles/tailscale-https.nix on every workstation.
  environment.systemPackages = [ hostSetupJmapMail ];

  age.secrets = lib.optionalAttrs hostEnrolled {
    jmap-mail-notify = mkSecret notifyFile;
    jmap-mail = mkSecret mailFile;
  };

  assertions = [
    {
      assertion = config.age.identityPaths != [ ];
      message = "JMAP mail agenix secrets require a host age identity path (profiles/tailscale-https.nix).";
    }
    {
      assertion = hasPair || (notifyType == null && mailType == null);
      message = "Provide jmap-mail-notify.age and jmap-mail.age together as regular files, or omit both.";
    }
    {
      assertion = validRules;
      message = "JMAP mail agenix enrollment requires every enrolled host key plus an independent administrator age recovery recipient (all recipients must be age1 public keys).";
    }
  ];
}
