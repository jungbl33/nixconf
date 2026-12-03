{
  config,
  lib,
  pkgs,
  ...
}:
let
  userName = "jungblee";
  hostSetupFingerprint = pkgs.writeShellApplication {
    name = "host-setup-fingerprint";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.fprintd
      pkgs.gnugrep
    ];
    text = ''
            # host-setup: Enroll fingerprint on Torvalds and verify reader state
            user_name=${lib.escapeShellArg userName}
            default_finger="right-index-finger"

            usage() {
              cat <<EOF
      Usage: host-setup-fingerprint [--list|--status] [--verify] [--force] [-f|--finger <name>]

      Enroll and verify biometric prints for '$user_name' on Torvalds
      (used only by Noctalia lockscreen and polkit-1).

      Options:
        --list, --status      List enrolled fingers for $user_name
        --verify              Verify an already-enrolled finger
        --force               Re-enroll even if the selected finger is already listed
        -f, --finger <name>   Finger slot (default: $default_finger)
        -h, --help            Show this help and firmware update notes

      First-time reader firmware steps (reboot/power-off may be required):
        lsusb | grep 06cb:00bd
        fwupdmgr get-devices && sudo fwupdmgr refresh && sudo fwupdmgr get-updates && sudo fwupdmgr update
      EOF
            }

            mode="enroll"
            force=false
            finger="$default_finger"

            while [[ $# -gt 0 ]]; do
              case "$1" in
                -h|--help)
                  usage
                  exit 0
                  ;;
                --list|--status)
                  mode="list"
                  shift
                  ;;
                --verify)
                  mode="verify"
                  shift
                  ;;
                --force)
                  force=true
                  shift
                  ;;
                -f|--finger)
                  if [[ $# -lt 2 ]]; then
                    printf 'host-setup-fingerprint: missing value for %s\n' "$1" >&2
                    exit 2
                  fi
                  finger="$2"
                  shift 2
                  ;;
                *)
                  printf 'host-setup-fingerprint: unknown argument: %s\n' "$1" >&2
                  usage >&2
                  exit 2
                  ;;
              esac
            done

            case "$mode" in
              list)
                fprintd-list "$user_name"
                ;;
              verify)
                exec fprintd-verify -f "$finger" "$user_name"
                ;;
              enroll)
                enrolled="$(fprintd-list "$user_name" 2>/dev/null || true)"
                if [[ "$force" == "false" ]] && printf '%s\n' "$enrolled" | grep -qF " - $finger:"; then
                  printf "Finger '%s' is already enrolled for %s:\n%s\n" "$finger" "$user_name" "$enrolled"
                  printf 'Use --force to re-enroll or --verify to test.\n'
                  exit 0
                fi
                fprintd-enroll -f "$finger" "$user_name"
                fprintd-list "$user_name"
                printf "Run 'host-setup-fingerprint --verify -f %s' to confirm.\n" "$finger"
                ;;
            esac
    '';
  };

  # This host security capability consumes the Noctalia lockscreen supplied by
  # Jungblee's workstation role, but Torvalds remains its composition authority.
  # Noctalia consumes fprintd directly so password and fingerprint remain
  # parallel choices. PAM paths stay password-only to avoid serial timeouts
  # and competing ownership of the sensor.
  passwordOnlyPamServices = [
    "chfn"
    "chpasswd"
    "chsh"
    "greetd"
    "groupadd"
    "groupdel"
    "groupmems"
    "groupmod"
    "login"
    "other"
    "passwd"
    "runuser"
    "runuser-l"
    "su"
    "sudo"
    "systemd-run0"
    "systemd-user"
    "useradd"
    "userdel"
    "usermod"
    "vlock"
  ];

  allowedFingerprintPamServices = [ "polkit-1" ];

  # The explicit list above avoids a module fixed-point dependency. This
  # derived postcondition makes a newly enabled PAM service fail evaluation
  # instead of silently broadening biometric authority.
  fingerprintPamServices = builtins.filter (
    name:
    let
      service = config.security.pam.services.${name};
    in
    service.enable && service.fprintAuth
  ) (builtins.attrNames config.security.pam.services);
in
{
  services.fprintd.enable = true;

  environment.systemPackages = [ hostSetupFingerprint ];

  security.pam.services =
    (lib.genAttrs passwordOnlyPamServices (_: {
      fprintAuth = false;
    }))
    // {
      polkit-1.fprintAuth = true;
    };
  home-manager.users.${userName}.programs.noctalia.settings.lockscreen.fingerprint = true;

  assertions = [
    {
      assertion = fingerprintPamServices == allowedFingerprintPamServices;

      message = ''
        Only polkit may use PAM fingerprint authentication.
        Noctalia uses fprintd directly; login, sudo, su, and remote
        administration must remain password- or key-authenticated.
      '';
    }
  ];
}
