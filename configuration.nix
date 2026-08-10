{ config, lib, pkgs, ... }:

{
  imports =
    [
      ./hardware-configuration.nix
      ./motd.nix
    ];

  boot.loader.grub.enable = true;
  boot.loader.grub.device = "/dev/vda";

  networking.hostName = "orion";
  networking.useDHCP = false;
  networking.interfaces.ens3.ipv4.addresses = [{
    address = "91.200.242.43";
    prefixLength = 24;
  }];
  networking.defaultGateway = "91.200.242.1";
  networking.nameservers = [ "8.8.8.8" ];

  services.openssh.enable = true;
  services.openssh.settings.PasswordAuthentication = false;
  services.openssh.settings.KbdInteractiveAuthentication = false;

  time.timeZone = "Europe/London";

  i18n.defaultLocale = "en_US.UTF-8";

  users.users.jungblee = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIObyLWrqdxvh8RNxAzKdwvcndApAK3Tu9KtQhcVvkgyk"
    ];
  };

  programs.ssh.knownHosts."github.com" = {
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
  };

  environment.systemPackages = with pkgs; [
    vim
    helix
    jujutsu
    jjui
    git
    lazygit
    gh
    zellij
    yazi
    nushell
    fzf
    fd
    dust
    fastfetch
    btop
    bat
    eza
    ripgrep
    zoxide
  ];
  environment.enableAllTerminfo = true;

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    show-trace = true;
    warn-dirty = false;
  };

  system.stateVersion = "26.05"; # Do NOT change this value!
}
