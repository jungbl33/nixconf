{ pkgs, ... }:
{
  # Keep the shared Nix editing capability available to terminal Helix,
  # desktop Zed, and Zed remote sessions. A project environment may still
  # shadow these defaults when it needs another version.
  home.packages = [
    pkgs.nixd
    pkgs.nixfmt
  ];

  programs.helix = {
    enable = true;
    defaultEditor = true;

    languages.language = [
      {
        name = "nix";
        language-servers = [ "nixd" ];
        formatter.command = "nixfmt";
        auto-format = true;
      }
    ];
  };
}
