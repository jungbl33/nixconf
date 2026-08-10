{
  remotePlay,
  lanTransfers,
  dedicatedServer,
}:
{ config, ... }:
{
  # Gaming extends the workstation's base device services. Keep ownership
  # separate, but reject the incomplete composition at evaluation time.
  assertions = [
    {
      assertion = config.hardware.graphics.enable;
      message = "Torvalds gaming requires the workstation graphics stack.";
    }
    {
      assertion = config.services.pipewire.enable && config.services.pipewire.alsa.enable;
      message = "Torvalds gaming requires PipeWire with ALSA support.";
    }
  ];

  programs.steam = {
    enable = true;
    gamescopeSession.enable = true;
    protontricks.enable = true;

    # The NixOS Steam module owns its 32-bit graphics/audio prerequisites.
    # Network exposure remains an explicit host decision at the call site.
    remotePlay.openFirewall = remotePlay;
    localNetworkGameTransfers.openFirewall = lanTransfers;
    dedicatedServer.openFirewall = dedicatedServer;
  };
}
