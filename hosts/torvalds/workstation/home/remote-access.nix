{ ... }:
{
  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    settings.orion = {
      HostName = "91.200.242.43";
      User = "jungblee";
      ForwardAgent = true;
    };
  };
}
