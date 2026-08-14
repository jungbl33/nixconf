{ config, pkgs, ... }:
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
    accept-flake-config = false;
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    require-sigs = true;
    show-trace = true;
    # A colocated Jujutsu repository routinely makes Git report a dirty tree.
    warn-dirty = false;
  };

  assertions = [
    {
      assertion = config.nix.settings.accept-flake-config == false;
      message = "The fleet trust policy must not accept flake-provided Nix configuration without prompting.";
    }
    {
      assertion = config.nix.settings.require-sigs == true;
      message = "The fleet trust policy must require signatures for substituted paths.";
    }
  ];

  programs.nh = {
    enable = true;
    clean = {
      enable = true;
      extraArgs = "--keep 5 --keep-since 7d";
    };
  };
}
