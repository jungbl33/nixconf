{ pkgs, ... }:
{
  # These tools execute on the host that owns the buffer. Keep them in the
  # shared user PATH so Helix, local Zed, CLI use, and Zed Remote on Orion all
  # resolve the same Nix-packaged implementations.
  home.packages = with pkgs; [
    basedpyright
    nixd
    nixfmt
    python3Packages.flake8
    python3Packages.mypy
    ruff
    ty
  ];
}
