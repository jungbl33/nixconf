{ ... }:
{
  # Trusted editor extensions may ship ordinary dynamically linked Linux
  # binaries. Expose NixOS's compatibility loader host-wide so local editors
  # and remote editor servers share the same execution boundary. This does not
  # trust, sandbox, download, or supply every library for those binaries; Nix
  # packages remain the preferred source for stable tooling.
  programs.nix-ld.enable = true;
}
