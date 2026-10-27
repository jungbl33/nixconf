{
  config,
  lib,
  pkgs,
  ...
}:
let
  # fzf 0.74.5 predates #4934's Nushell input/terminal fix. Drop this
  # backport when the pinned package ships it: https://github.com/junegunn/fzf/pull/4934
  needsBackport =
    pkgs.fzf.version == "0.74.5"
    && lib.versionAtLeast config.programs.nushell.package.version "0.116.1";
  completion = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/junegunn/fzf/55c122f1a0e1340546c8709682bea5561fe0e8fd/shell/completion.nu";
    hash = "sha256-O+2LEwn2A++nnvuwg/aFyZ+gfSQuEoMYsa9Q/pCyx1U=";
  };
in
{
  programs.fzf = {
    enable = true;
    package =
      if needsBackport then
        pkgs.symlinkJoin {
          name = "fzf-${pkgs.fzf.version}-nushell-completion";
          inherit (pkgs.fzf) version;
          meta = pkgs.fzf.meta // {
            outputsToInstall = [ "out" ];
          };
          paths = [
            pkgs.fzf
            pkgs.fzf.man
          ];
          postBuild = ''
            ln -sfn ${completion} "$out/share/fzf/completion.nu"
          '';
        }
      else
        pkgs.fzf;
  };
}
