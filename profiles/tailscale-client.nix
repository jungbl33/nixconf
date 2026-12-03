{
  config,
  lib,
  pkgs,
  ...
}:
let
  advertisesExitNode =
    lib.elem "--advertise-exit-node" config.services.tailscale.extraSetFlags
    || lib.elem "--advertise-exit-node" config.services.tailscale.extraUpFlags;
  routingMode = config.services.tailscale.useRoutingFeatures;
  hostSetupTailscale = pkgs.writeShellApplication {
    name = "host-setup-tailscale";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.tailscale
    ];
    text = ''
            # host-setup: Enroll this host into the tailnet via QR login
            routing_mode=${lib.escapeShellArg routingMode}
            advertises_exit_node=${if advertisesExitNode then "true" else "false"}
            extra_up_flags=(${lib.escapeShellArgs config.services.tailscale.extraUpFlags})
            extra_set_flags=(${lib.escapeShellArgs config.services.tailscale.extraSetFlags})

            usage() {
              cat <<EOF
      Usage: host-setup-tailscale [--status] [--force] [-- <tailscale up args...>]

      Enroll this host ($(uname -n)) into the tailnet via interactive QR login.
      Declared routing mode: $routing_mode (advertises exit node: $advertises_exit_node)

      Options:
        --status    Show current tailnet connection and exit non-zero if not Running
        --force     Run 'sudo tailscale up --qr' even when already Running
        -h, --help  Show this help and post-enrollment notes

      After QR enrollment:
      EOF
              if [[ "$advertises_exit_node" == "true" ]]; then
                cat <<'EOF'
        - In Tailscale Admin Console -> Machines -> this host -> Edit route settings,
          approve "Use as exit node" and allow owner access to autogroup:internet.
      EOF
              else
                cat <<'EOF'
        - Optional exit node via Orion:
            sudo tailscale set --exit-node orion
            sudo tailscale set --exit-node ""
      EOF
              fi
            }

            run_as_root() {
              if [[ "$(id -u)" -eq 0 ]]; then
                "$@"
              else
                sudo "$@"
              fi
            }

            print_exit_node_note() {
              if [[ "$advertises_exit_node" == "true" ]]; then
                printf '\nReminder: approve "Use as exit node" in Tailscale Admin Console -> Edit route settings\n'
                printf 'and permit autogroup:internet if ACLs are restricted.\n'
              fi
            }

            mode="setup"
            force=false
            extra_args=()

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
                --force)
                  force=true
                  shift
                  ;;
                --)
                  shift
                  extra_args+=("$@")
                  break
                  ;;
                *)
                  extra_args+=("$1")
                  shift
                  ;;
              esac
            done

            status_json=""
            backend_state="Unavailable"
            if status_json="$(tailscale status --json 2>/dev/null)"; then
              backend_state="$(printf '%s\n' "$status_json" | jq -r '.BackendState // "Unknown"')"
            fi

            if [[ "$mode" == "status" ]]; then
              printf 'Host: %s (routing=%s, advertises_exit_node=%s)\n' "$(uname -n)" "$routing_mode" "$advertises_exit_node"
              printf 'BackendState: %s\n' "$backend_state"
              if [[ -n "$status_json" ]]; then
                printf '%s\n' "$status_json" | jq -r '"Self: \(.Self.HostName // "-") (\(.Self.DNSName // "-")) IPs: \((.TailscaleIPs // []) | join(", "))"'
              fi
              print_exit_node_note
              if [[ "$backend_state" == "Running" ]]; then
                exit 0
              else
                exit 1
              fi
            fi

            if [[ "$backend_state" == "Running" && "$force" == "false" && ''${#extra_args[@]} -eq 0 ]]; then
              printf 'Tailscale is already enrolled and Running on %s.\n' "$(uname -n)"
              printf '%s\n' "$status_json" | jq -r '"Self: \(.Self.HostName // "-") (\(.Self.DNSName // "-")) IPs: \((.TailscaleIPs // []) | join(", "))"'
              printf 'Re-run with --force to invoke tailscale up --qr again.\n'
              print_exit_node_note
              exit 0
            fi

            run_as_root tailscale up --qr "''${extra_up_flags[@]}" "''${extra_args[@]}"
            if [[ ''${#extra_set_flags[@]} -gt 0 ]]; then
              run_as_root tailscale set "''${extra_set_flags[@]}"
            fi
            print_exit_node_note
    '';
  };
in
{
  # Fleet-wide private transport. Device enrollment remains mutable operator
  # state so no reusable Tailscale credential enters the Nix store.
  environment.systemPackages = [ hostSetupTailscale ];

  services.tailscale = {
    enable = true;
    openFirewall = true;
    # Allow optional exit-node use without selecting one for the user.
    useRoutingFeatures = lib.mkDefault "client";
  };

  assertions = [
    {
      assertion = config.networking.firewall.enable;
      message = "The fleet Tailscale client requires the NixOS firewall to remain enabled.";
    }
    {
      assertion = config.services.tailscale.authKeyFile == null;
      message = "Fleet Tailscale enrollment is interactive operator state; an auth key must not be owned by Nix.";
    }
    {
      assertion =
        !(builtins.elem config.services.tailscale.interfaceName config.networking.firewall.trustedInterfaces);
      message = "The Tailscale interface must not bypass the host firewall as a globally trusted interface.";
    }
  ];
}
