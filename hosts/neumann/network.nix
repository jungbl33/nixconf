{
  # This profile is a hardware/network fact copied from the source Neuru
  # deployment. Keeping it host-local makes the interface name and private
  # address easy to audit without turning one LAN's topology into workstation
  # policy.
  networking.networkmanager = {
    enable = true;
    ensureProfiles.profiles."INS static enp5s0" = {
      connection = {
        id = "INS static enp5s0";
        type = "ethernet";
        interface-name = "enp5s0";
        autoconnect = "true";
      };
      ipv4 = {
        method = "manual";
        address1 = "172.30.1.101/24,172.30.1.254";
        dns = "1.1.1.1;8.8.8.8;";
      };
      ipv6.method = "ignore";
    };
  };

  services.resolved.enable = true;
}
