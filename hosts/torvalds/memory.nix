{
  # This is intentionally host-local: RAM capacity, physical swap, storage
  # pressure, and the preferred reclaim policy are hardware-sensitive facts.
  # Torvalds pairs a 32 GiB swapfile with zram at priority 10.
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
