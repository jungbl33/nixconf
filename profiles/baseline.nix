{ pkgs, ... }:
{
  # Fleet-wide operator contract: both hosts expose the same base locale,
  # terminal knowledge, Nix workflow, recovery tools, and bounded GC policy.
  # Keep this assembly intact while every real host adopts it as one result;
  # extract a narrower profile only after a host independently omits or changes
  # one of those decisions or gives it a different lifecycle owner.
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
