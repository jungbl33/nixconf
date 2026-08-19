{
  # This is intentionally host-local: RAM capacity, physical swap, storage
  # pressure, and the preferred reclaim policy are hardware-sensitive facts.
  # Torvalds currently uses the same values as Turing, but that equality is a
  # deliberate initial policy, not a shared ownership boundary.
  zramSwap = {
    enable = true;
    memoryPercent = 150;
    priority = 10;
  };

  swapDevices = [
    {
      device = "/swap/swapfile";
      size = 32768;
    }
  ];

  boot.kernel.sysctl = {
    "vm.swappiness" = 150;
    "vm.watermark_boost_factor" = 20000;
    "vm.watermark_scale_factor" = 40;
  };
}
