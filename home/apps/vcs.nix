{
  pkgs,
  ...
}:
let
  hostSetupGh = pkgs.writeShellApplication {
    name = "host-setup-gh";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gh
    ];
    text = builtins.readFile ./host-setup-gh.sh;
  };
in
{
  # Jujutsu invokes the Watchman CLI for large working-copy snapshots.
  home.packages = [
    pkgs.watchman
    hostSetupGh
  ];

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
          # Sign unsigned local main commits before pushing main. When a local
          # main commit was already uploaded unsigned under an integration
          # bookmark on the same remote, bare `jj git push -b main` skips
          # sign-on-push because the object already exists on origin.
          push-main = [
            "util"
            "exec"
            "--"
            "sh"
            "-c"
            ''jj sign -r 'main@origin..main & ~signed() & mine()' && jj git push --bookmark main "$@"''
            "jj-push-main"
          ];
        };

        # Sign every unsigned outgoing commit on main/master/trunk plus any
        # pushed bookmark tip, without re-signing deep unmerged topic stacks.
        revsets.git-sign-on-push = ''~signed() & mine() & (::bookmarks(exact:"main") | ::bookmarks(exact:"master") | ::bookmarks(exact:"trunk") | bookmarks())'';
      };
    };

    jjui = {
      enable = true;
      settings.revisions.revset = "::(immutable_heads()..) | heads(all())";
    };

    lazygit.enable = true;

    nushell.shellAliases.jjbla = "jj b l -a";
  };
}
