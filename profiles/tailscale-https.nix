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
  hostSetupAgeKey =
    if hostIdentityPath == null then
      null
    else
      let
        keyDir = builtins.dirOf hostIdentityPath;
      in
      pkgs.writeShellApplication {
        name = "host-setup-age-key";
        runtimeInputs = [
          pkgs.age
          pkgs.coreutils
        ];
        text = ''
                    # host-setup: Bootstrap or display this host's /etc/age/host.key identity
                    key_path=${lib.escapeShellArg hostIdentityPath}
                    key_dir=${lib.escapeShellArg keyDir}
                    host_name=${lib.escapeShellArg config.networking.hostName}

                    usage() {
                      cat <<EOF
          Usage: host-setup-age-key [--status] [--public-key]

          Idempotently create $key_path (mode 0400 root:root) if missing and print its
          age1... public key. Never overwrites an existing non-empty identity key.

          Options:
            --status      Report key presence and public key (exits non-zero if missing)
            --public-key  Print only the age1... public key (exits non-zero if missing)
            -h, --help    Show this help and next agenix enrollment steps

          Next steps after printing the public key:
            1. Add the host key and admin recovery key to hosts/$host_name/tailscale-agenix-rules.nix.
            2. Rekey/create hosts/$host_name/tailscale-cloudflare-dns.age and wire dnsSecretEnrollment.
            3. Apply with nh os switch.
          EOF
                    }

                    run_as_root() {
                      if [[ "$(id -u)" -eq 0 ]]; then
                        "$@"
                      else
                        sudo "$@"
                      fi
                    }

                    mode="setup"
                    while [[ $# -gt 0 ]]; do
                      case "$1" in
                        -h|--help)
                          usage
                          exit 0
                          ;;
                        --status)
                          mode="status"
                          shift
                          ;;
                        --public-key)
                          mode="public-key"
                          shift
                          ;;
                        *)
                          printf 'host-setup-age-key: unknown argument: %s\n' "$1" >&2
                          usage >&2
                          exit 2
                          ;;
                      esac
                    done

                    case "$mode" in
                      status)
                        if run_as_root test -d "$key_dir"; then
                          printf 'Identity directory: present (%s)\n' "$key_dir"
                        else
                          printf 'Identity directory: missing (%s)\n' "$key_dir"
                        fi
                        if run_as_root test -s "$key_path"; then
                          pub_key="$(run_as_root age-keygen -y "$key_path")"
                          printf 'Host identity key: present (%s)\n' "$key_path"
                          printf 'Public key: %s\n' "$pub_key"
                          exit 0
                        fi
                        printf 'Host identity key: missing (%s)\n' "$key_path"
                        printf "Run 'host-setup-age-key' to generate it.\n"
                        exit 1
                        ;;
                      public-key)
                        if ! run_as_root test -s "$key_path"; then
                          printf "host-setup-age-key: missing %s (run 'host-setup-age-key' first).\n" "$key_path" >&2
                          exit 1
                        fi
                        exec_cmd=(age-keygen -y "$key_path")
                        run_as_root "''${exec_cmd[@]}"
                        ;;
                      setup)
                        run_as_root install -d -m 0700 -o root -g root "$key_dir"
                        if ! run_as_root test -s "$key_path"; then
                          run_as_root age-keygen -o "$key_path"
                          run_as_root chmod 0400 "$key_path"
                          printf 'Created new host age identity at %s\n' "$key_path"
                        else
                          printf 'Host age identity already exists at %s (keeping existing key).\n' "$key_path"
                        fi
                        pub_key="$(run_as_root age-keygen -y "$key_path")"
                        printf 'Public key: %s\n' "$pub_key"
                        printf 'Next: update hosts/%s/tailscale-agenix-rules.nix and rekey DNS secret before nh os switch.\n' "$host_name"
                        ;;
                    esac
        '';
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
      assertion =
        dnsSecretEnrollment == null || builtins.any (lib.hasPrefix "age1") dnsSecretEnrollment.recipients;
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
