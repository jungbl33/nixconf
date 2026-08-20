{
  # This is intentionally host-local: RAM capacity and reclaim policy may
  # match Torvalds today, while Turing's physical swap device remains the
  # hardware-discovered partition declared in hardware-configuration.nix.
  zramSwap = {
    enable = true;
    memoryPercent = 150;
    # Prefer compressed RAM, then fall back to the hardware swap partition.
    priority = 100;
  };

  boot.kernel.sysctl = {
    "vm.swappiness" = 150;
    "vm.watermark_boost_factor" = 20000;
    "vm.watermark_scale_factor" = 40;
  };
}
