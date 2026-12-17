{
  zramSwap = {
    enable = true;
    # Vega has 6 GiB RAM (5.8 GiB usable). Keep compressed swap ahead of the
    # persistent swapfile so backup, cache, and storage workloads stay responsive.
    memoryPercent = 150;
    priority = 100;
    algorithm = "zstd";
  };

  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 4096;
      priority = 10;
    }
  ];

  boot.kernel.sysctl = {
    # Keep Vega zram-first so background services have room to recover under load.
    "vm.swappiness" = 150;
    "vm.watermark_boost_factor" = 20000;
    "vm.watermark_scale_factor" = 40;
  };
}
