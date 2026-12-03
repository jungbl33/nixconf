{
  agenixNixosModule ? null,
  userName,
  enrollment ? null,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hostName = config.networking.hostName;
  hostEnrolled = enrollment != null && builtins.elem hostName enrollment.hosts;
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
in
{
  imports = lib.optional (agenixNixosModule != null) agenixNixosModule;

  # Ensure age-keygen is available on workstations even when tailscale-https is absent.
  environment.systemPackages = [ pkgs.age ];

  systemd.tmpfiles.rules = [
    "d /etc/age 0700 root root -"
  ];

  age = {
    # Yield to host/profile identity configuration when both are composed.
    identityPaths = lib.mkDefault [ "/etc/age/host.key" ];
    secrets = lib.optionalAttrs hostEnrolled {
      fastmail-jmap-notify = mkSecret enrollment.notifyFile;
      fastmail-jmap-mail = mkSecret enrollment.mailFile;
    };
  };

  assertions = [
    {
      assertion =
        enrollment == null
        || (
          hasIndependentRecovery enrollment.hosts enrollment.notifyRecipients
          && hasIndependentRecovery enrollment.hosts enrollment.mailRecipients
        );
      message = "Fastmail JMAP agenix enrollment requires an independent administrator age recovery recipient in addition to enrolled host keys.";
    }
  ];
}
