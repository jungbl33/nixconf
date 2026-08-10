{ pkgs, ... }:
{
  environment.systemPackages = [
    pkgs.git
    pkgs.vim
    pkgs.nix-inspect
  ];
  environment.enableAllTerminfo = true;
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    show-trace = true;
    # A colocated Jujutsu repository routinely makes Git report a dirty tree.
    warn-dirty = false;
  };

  programs.nh = {
    enable = true;
    clean = {
      enable = true;
      extraArgs = "--keep 5 --keep-since 7d";
    };
  };
}
