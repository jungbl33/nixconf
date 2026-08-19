{
  # TuneD is the sole profile manager. The hardware profile otherwise enables
  # TLP by default, which would create two competing policy engines.
  services.tuned.enable = true;
  services.tlp.enable = false;

  # logind owns physical power-button semantics. Noctalia's delay inhibitor
  # locks the compositor session before this suspend transaction completes.
  services.logind.settings.Login.HandlePowerKey = "suspend";
}
