{
  zramSwap = {
    enable = true;
    memoryPercent = 100;
    priority = 100;
  };

  swapDevices = [
    {
      device = "/swap/swapfile";
      size = 2048;
      priority = 10;
    }
  ];
}
