{
  # Keep the existing profile identity, but obtain IPv4 settings from the LAN.
  networking.networkmanager.ensureProfiles.profiles."INS static enp5s0" = {
    connection = {
      id = "INS static enp5s0";
      type = "ethernet";
      interface-name = "enp5s0";
      autoconnect = "true";
    };
    ipv4.method = "auto";
    ipv6.method = "ignore";
  };
}
