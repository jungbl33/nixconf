{
  zramSwap = {
    enable = true;
    # Orion has 8 GiB RAM. Give bursty headless workloads a larger compressed
    # tier before falling back to the slower persistent swapfile.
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
    # Keep Orion zram-first so services have more time to recover under load.
    "vm.swappiness" = 150;
    "vm.watermark_boost_factor" = 20000;
    "vm.watermark_scale_factor" = 40;
  };
}
