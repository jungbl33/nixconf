{
  config,
  lib,
  pkgs,
  ...
}:
{
  # Jujutsu invokes the Watchman CLI for large working-copy snapshots.
  home.packages = [ pkgs.watchman ];

  programs = {
    gh.enable = true;

    jujutsu = {
      enable = true;
      settings = {
        user = {
          name = "jungblee";
          email = "jungblee@student.42gyeongsan.kr";
        };

        ui = {
          editor = "hx";
          default-command = [ "log" ];
        };

        signing = {
          behavior = "drop";
          backend = "ssh";
          key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBMcC3Kw9vXOtBbZXf2Xb1M06E58weWBzSupj6gCElA6";
        };

        # Use Watchman for change discovery. Keep its optional background
        # snapshot trigger off: that would add wakeups and jj metadata writes
        # for every edit, while explicit jj commands remain the snapshot
        # boundary for this repository.
        fsmonitor = {
          backend = "watchman";
          watchman."register-snapshot-trigger" = false;
        };

        revset-aliases = {
          "closest_merge(to)" = "heads(::to & merges())";
        };

        aliases = {
          stack = [
            "rebase"
            "--after"
            "trunk()"
            "--before"
            "closest_merge(@)"
            "--revision"
          ];
          stage = [
            "stack"
            "closest_merge(@)+:: ~ empty()"
          ];
          restack = [
            "rebase"
            "--onto"
            "trunk()"
            "--source"
            "roots(trunk()..) & mutable()"
            "--simplify-parents"
          ];
        };
      }
      # 0.47.1 replaces the boolean with a revset. Orion's older jj still
      # needs the boolean to preserve the same publication-time signing.
      // (
        if lib.versionAtLeast config.programs.jujutsu.package.version "0.47.1" then
          { revsets.git-sign-on-push = "~signed() & mine()"; }
        else
          { git.sign-on-push = true; }
      );
    };

    jjui = {
      enable = true;
      settings.revisions.revset = "::(immutable_heads()..) | heads(all())";
    };

    lazygit.enable = true;

    nushell.shellAliases.jjbla = "jj b l -a";
  };
}
