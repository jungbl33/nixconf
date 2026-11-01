{ config, pkgs, ... }:
{
  # Fleet-wide operator contract: every host exposes the same base locale,
  # terminal knowledge, Nix workflow, recovery tools, and bounded GC policy.
  # Keep this assembly intact while every real host adopts it as one result;
  # extract a narrower profile only after a host independently omits or changes
  # one of those decisions or gives it a different lifecycle owner.
  environment.systemPackages = [
    pkgs.git
    pkgs.vim
    pkgs.nix-inspect
    # SSH from Ghostty needs this on headless hosts too; ncurses already covers tmux.
    pkgs.ghostty.terminfo
  ];
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    accept-flake-config = false;
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Agent packages come from Numtide's separately pinned graph. Keep the
    # daemon allowlist here so an unprivileged client may opt into this exact
    # substituter without becoming a trusted user.
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
    require-sigs = true;
    show-trace = true;
    trusted-substituters = [ "https://cache.numtide.com" ];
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
      # Preserve project environments and input sources between visits.
      extraArgs = "--keep 5 --keep-since 7d --no-direnv";
    };
  };
}
