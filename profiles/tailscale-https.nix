{
  agenixNixosModule,
  dnsSecretEnrollment ? null,
  hostIdentityPath ? null,
  t3ProxyPort ? null,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = "${config.networking.hostName}.tailscale.jungbl33.com";
  acmeEmail = "dlwjdqls0828@gmail.com";
  tailscaleInterface = config.services.tailscale.interfaceName;
  secretPath =
    if dnsSecretEnrollment == null then
      "/run/agenix/tailscale-cloudflare-dns"
    else
      config.age.secrets.tailscale-cloudflare-dns.path;
  certConfig = config.security.acme.certs.${domain};
  needsConditionGate = certConfig.environmentFile == null || certConfig.environmentFile == secretPath;
  ageRecipients =
    if dnsSecretEnrollment == null then
      [ ]
    else
      lib.unique (builtins.filter (lib.hasPrefix "age1") dnsSecretEnrollment.recipients);
  # Workstations decrypt with a native age host key (`age1...`), so they need
  # at least two distinct `age1` recipients to guarantee an independent recovery
  # key alongside the host key; SSH-keyed hosts only need the recovery key.
  minAgeRecipients = if hostIdentityPath == null then 1 else 2;
  hostSetupAgeKey =
    if hostIdentityPath == null then
      null
    else
      pkgs.writeShellApplication {
        name = "host-setup-age-key";
        runtimeInputs = [
          pkgs.age
          pkgs.coreutils
        ];
        runtimeEnv = {
          KEY_PATH = hostIdentityPath;
          KEY_DIR = builtins.dirOf hostIdentityPath;
          HOST_NAME = config.networking.hostName;
        };
        text = builtins.readFile ./host-setup-age-key.sh;
      };
in
{
  imports = [ agenixNixosModule ];

  # Ensure age-keygen is available for host identity bootstrap and recovery.
  environment.systemPackages = [ pkgs.age ] ++ lib.optional (hostSetupAgeKey != null) hostSetupAgeKey;

  # Keep workstation host age identities in a root-only directory without
  # enabling sshd on desktops or laptops.
  systemd.tmpfiles.rules = lib.mkIf (hostIdentityPath != null) [
    "d ${builtins.dirOf hostIdentityPath} 0700 root root -"
  ];

  age = {
    identityPaths = lib.mkIf (hostIdentityPath != null) [ hostIdentityPath ];
    secrets = lib.optionalAttrs (dnsSecretEnrollment != null) {
      tailscale-cloudflare-dns = {
        file = dnsSecretEnrollment.file;
        owner = "root";
        group = "root";
        mode = "0400";
      };
    };
  };

  assertions = [
    {
      assertion = config.services.tailscale.enable;
      message = "Tailscale HTTPS requires services.tailscale.enable.";
    }
    {
      assertion = config.networking.firewall.enable;
      message = "Tailscale HTTPS requires the NixOS firewall to remain enabled.";
    }
    {
      assertion = !config.services.caddy.openFirewall;
      message = "Tailscale HTTPS must keep services.caddy.openFirewall disabled so ports 80 and 443 stay closed outside Tailscale.";
    }
    {
      assertion = dnsSecretEnrollment == null || builtins.length ageRecipients >= minAgeRecipients;
      message = "Tailscale HTTPS agenix enrollment requires an independent administrator age recovery recipient.";
    }
  ];

  security.acme = {
    acceptTerms = true;
    defaults.email = lib.mkDefault acmeEmail;
    certs.${domain} = {
      extraDomainNames = [ "*.${domain}" ];
      dnsProvider = lib.mkDefault "cloudflare";
      dnsResolver = lib.mkDefault "1.1.1.1:53";
      environmentFile = lib.mkIf (dnsSecretEnrollment != null) (lib.mkDefault secretPath);
      group = lib.mkDefault config.services.caddy.group;
    };
  };

  # Skip ACME renewal cleanly until the decrypted agenix secret exists so
  # unenrolled hosts or fresh installs switch and boot without failed units.
  systemd.services."acme-order-renew-${domain}".unitConfig.ConditionPathExists =
    lib.mkIf needsConditionGate secretPath;

  # Trigger certificate ordering when a host switches from unenrolled to an
  # agenix-backed environmentFile, since NixOS only watches the renew script.
  systemd.services."acme-${domain}".restartTriggers = [
    (toString (certConfig.environmentFile or ""))
  ];

  services.caddy = {
    enable = true;
    openFirewall = false;
    globalConfig = ''
      auto_https disable_redirects
    '';
    virtualHosts = {
      ${domain} = {
        useACMEHost = domain;
        extraConfig = lib.mkDefault ''
          respond "Tailscale HTTPS ready on ${domain}" 200
        '';
      };
    }
    // lib.optionalAttrs (t3ProxyPort != null) {
      "t3.${domain}" = {
        useACMEHost = domain;
        extraConfig = ''
          reverse_proxy http://127.0.0.1:${toString t3ProxyPort}
        '';
      };
    };
  };

  # Accept HTTPS only on the Tailscale interface so public and LAN interfaces
  # keep ports 80 and 443 closed.
  networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts = [ 443 ];
}
