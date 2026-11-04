{
  zramSwap = {
    enable = true;
    # Orion has 8 GiB RAM and a tight 59 GiB root disk. Compressed zram alone
    # absorbs bursty headless spikes without pinning a 4 GiB swapfile on disk.
    memoryPercent = 150;
    priority = 100;
    algorithm = "zstd";
  };

  boot.kernel.sysctl = {
    # Keep Orion zram-first so services have more time to recover under load.
    "vm.swappiness" = 150;
    "vm.watermark_boost_factor" = 20000;
    "vm.watermark_scale_factor" = 40;
  };
}
