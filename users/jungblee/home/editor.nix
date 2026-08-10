{ pkgs, ... }:
{
  # The public editor capsule includes the Nix backends it names. Project
  # environments remain authoritative because Home Manager appends these
  # packages to Helix's PATH rather than exposing them ahead of the caller.
  programs.helix = {
    enable = true;
    defaultEditor = true;
    extraPackages = with pkgs; [
      nil
      nixfmt
    ];
  };
}
