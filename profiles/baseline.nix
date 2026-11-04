{ config, pkgs, ... }:
let
  hostSetup = pkgs.writeShellApplication {
    name = "host-setup";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
    ];
    text = builtins.readFile ./host-setup.sh;
  };
in
{
  # Fleet-wide operator contract: every host exposes the same base locale,
  # terminal knowledge, Nix workflow, recovery tools, and bounded GC policy.
  # Keep this assembly intact while every real host adopts it as one result;
  # extract a narrower profile only after a host independently omits or changes
  # one of those decisions or gives it a different lifecycle owner.
  environment.systemPackages = [
    hostSetup
    pkgs.attic-client
    pkgs.git
    pkgs.vim
    pkgs.nix-inspect
    # SSH from Ghostty needs this on headless hosts too; ncurses already covers tmux.
    pkgs.ghostty.terminfo
  ];
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    accept-flake-config = true;
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Default fleet caches (Numtide + Vega's Tailscale-only Attic cache).
    # The named operator's additional daemon rights belong to the user capsule;
    # other users need this allowlist.
    extra-substituters = [
      "https://cache.numtide.com"
      "http://vega:8080/nixconf"
    ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
      "nixconf:QZRVz1HIm8dzeD/vKaA60Y6aQJDy+M+8Md+yeY8f0kI="
    ];
    require-sigs = true;
    show-trace = true;
    trusted-substituters = [
      "https://cache.numtide.com"
      "http://vega:8080/nixconf"
    ];
    # A colocated Jujutsu repository routinely makes Git report a dirty tree.
    warn-dirty = false;
  };

  assertions = [
    {
      assertion = config.nix.settings.accept-flake-config == true;
      message = "The fleet workflow must accept flake-provided Nix configuration without a per-command flag.";
    }
    {
      assertion = config.nix.settings.require-sigs == true;
      message = "The fleet trust policy must require signatures for substituted paths.";
    }
  ];

  # Default `nh os` operations across all hosts (including hosts without a
  # local checkout) to the published personal integration bookmark rather than
  # changing `NH_FLAKE`: `doctor.nu` and `host-setup fastmail` expect
  # `NH_FLAKE` to point at a local filesystem checkout. Using
  # `sessionVariables` exports it through PAM (including non-interactive SSH
  # sessions) and `/etc/set-environment`, while explicit installables such as
  # `nh os switch .` still override it for local testing.
  environment.sessionVariables.NH_OS_FLAKE = "github:jungbl33/nixconf/push-mlnyurqqulwu";

  programs.nh = {
    enable = true;
    clean = {
      enable = true;
      # Preserve project environments and input sources between visits.
      extraArgs = "--keep 5 --keep-since 7d --no-direnv";
    };
  };

  # Spread missed persistent weekly GC runs away from immediate post-boot I/O.
  systemd.timers.nh-clean.timerConfig.RandomizedDelaySec = "15m";
}
