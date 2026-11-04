{
  lib ? null,
  pkgs ? null,
  jjStarshipBin ? if lib != null && pkgs != null then lib.getExe pkgs.jj-starship else "jj-starship",
}:
{
  add_newline = true;

  character = {
    success_symbol = "[➜](bold green)";
    error_symbol = "[➜](bold red)";
  };

  custom.jj = {
    when = "${jjStarshipBin} detect";
    shell = [ jjStarshipBin ];
    format = "$output ";
  };

  git_branch.disabled = true;
  git_status.disabled = true;
}
