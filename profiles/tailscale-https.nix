{
  agenixNixosModule,
  dnsSecretEnrollment ? null,
  hostIdentityPath ? null,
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
in
{
  imports = [ agenixNixosModule ];

  # Ensure age-keygen is available for host identity bootstrap and recovery.
  environment.systemPackages = [ pkgs.age ];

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
      assertion =
        dnsSecretEnrollment == null || builtins.any (lib.hasPrefix "age1") dnsSecretEnrollment.recipients;
      message = "Tailscale HTTPS agenix enrollment requires an independent administrator age recovery recipient.";
    }
  ];

  security.acme = {
    acceptTerms = true;
    defaults.email = lib.mkDefault acmeEmail;
    certs.${domain} = {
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

  services.caddy = {
    enable = true;
    openFirewall = false;
    globalConfig = ''
      auto_https disable_redirects
    '';
    virtualHosts.${domain} = {
      useACMEHost = domain;
      extraConfig = lib.mkDefault ''
        respond "Tailscale HTTPS ready on ${domain}" 200
      '';
    };
  };

  # Accept HTTPS only on the Tailscale interface so public and LAN interfaces
  # keep ports 80 and 443 closed.
  networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts = [ 443 ];
}
