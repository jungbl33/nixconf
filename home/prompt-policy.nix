{ lib, pkgs }:
{
  add_newline = true;

  character = {
    success_symbol = "[➜](bold green)";
    error_symbol = "[➜](bold red)";
  };

  custom.jj = {
    when = "${lib.getExe pkgs.jj-starship} detect";
    shell = [ (lib.getExe pkgs.jj-starship) ];
    format = "$output ";
  };

  git_branch.disabled = true;
  git_status.disabled = true;
}
