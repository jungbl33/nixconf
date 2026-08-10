{ ... }:
{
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

        git.sign-on-push = true;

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
