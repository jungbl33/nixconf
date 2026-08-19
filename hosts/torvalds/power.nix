{
  # This remains host-local because firmware, GPU, battery, and physical
  # button behavior can change the correct power policy independently.
  services.tuned.enable = true;
  services.tlp.enable = false;
  services.logind.settings.Login.HandlePowerKey = "suspend";
}
