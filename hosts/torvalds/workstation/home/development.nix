{ pkgs, ... }:
{
  # Torvalds supplies editor backends, while each project owns its compiler,
  # checker versions, formatting policy, and language-specific build inputs.
  programs.helix = {
    extraPackages = with pkgs; [
      basedpyright
      clang-tools
      ruff
    ];

    languages = {
      language-server = {
        basedpyright = {
          command = "basedpyright-langserver";
          args = [ "--stdio" ];
        };
        ruff = {
          command = "ruff";
          args = [ "server" ];
        };
      };

      language = [
        {
          name = "python";
          language-servers = [
            "basedpyright"
            "ruff"
          ];
        }
      ];
    };
  };
}
