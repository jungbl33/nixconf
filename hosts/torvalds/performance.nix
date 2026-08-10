{
  # This is one reclaim policy: compressed RAM is the preferred swap tier and
  # the disk swapfile is the capacity fallback. Benchmark the values together
  # rather than tuning one independently of the others.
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

  # tuned is the sole power/performance profile manager on this host.
  services.tuned.enable = true;
  services.tlp.enable = false;

  boot.kernel.sysctl = {
    # Prefer reclaim into compressed zram before memory pressure becomes acute.
    "vm.swappiness" = 150;
    # Preserve proactive fragmentation reclaim and free-page headroom.
    "vm.watermark_boost_factor" = 20000;
    "vm.watermark_scale_factor" = 40;
  };
}
