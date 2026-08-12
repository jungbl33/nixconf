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

    settings = {
      editor = {
        bufferline = "multiple";
        line-number = "relative";
        cursorline = true;
        color-modes = true;

        whitespace.render = {
          space = "all";
          tab = "all";
        };

        cursor-shape = {
          insert = "bar";
          normal = "block";
          select = "underline";
        };
      };

      keys.normal."C-y" = [
        ":sh rm -f /tmp/unique-ca1ea106"
        ":insert-output yazi \"%{buffer_name}\" --chooser-file=/tmp/unique-ca1ea106"
        ":sh printf \"\\x1b[?1049h\\x1b[?2004h\" > /dev/tty"
        ":open %sh{cat /tmp/unique-ca1ea106}"
        ":redraw"
        ":set mouse false"
        ":set mouse true"
      ];
    };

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
