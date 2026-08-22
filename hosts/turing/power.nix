{ pkgs, ... }:
{
  # This remains host-local because firmware, GPU, battery, and physical
  # button behavior can change the correct power policy independently.
  services.tuned.enable = true;
  services.tlp.enable = false;
  services.logind.settings.Login.HandlePowerKey = "suspend";

  # The GX701GX's failed volume keys resume deep sleep through XHC before
  # keyd can suppress their input events. Disabling XHC manually was verified
  # to prevent the wake. This intentionally disables wake via every input
  # attached to XHC; use the physical power button to recover. Remove this
  # host-local workaround once the built-in keyboard is repaired.
  systemd.services.turing-disable-xhc-wake = {
    description = "Disable XHC wake for Turing's faulty media keys";
    wantedBy = [ "sleep.target" ];
    before = [ "sleep.target" ];
    unitConfig.StopWhenUnneeded = true;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      if ${pkgs.gnugrep}/bin/grep -Eq '^[[:space:]]*XHC[[:space:]].*\*enabled' /proc/acpi/wakeup; then
        printf '%s\n' XHC > /proc/acpi/wakeup
      fi
    '';
  };
}
