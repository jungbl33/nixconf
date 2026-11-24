let
  inherit (import ../../language-policy.nix) basedpyrightAnalysis ruffSettings;
  # Every command in one Helix process is spawned by the same parent. Its PID
  # gives the Yazi chooser a private rendezvous path without persistent state.
  helixYaziChooserPath = "$XDG_RUNTIME_DIR/helix-yazi-$PPID";
in
{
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
          space = "none";
          tab = "all";
        };

        cursor-shape = {
          insert = "bar";
          normal = "block";
          select = "underline";
        };
      };

      keys.normal."C-y" = [
        '':sh rm -f -- "${helixYaziChooserPath}"''
        '':insert-output umask 077; yazi --chooser-file="${helixYaziChooserPath}"''
        '':sh printf '\033[?1049h\033[?2004h' > /dev/tty''
        '':open %sh{cat -- "${helixYaziChooserPath}" 2>/dev/null; rm -f -- "${helixYaziChooserPath}"}''
        ":redraw"
        ":set mouse false"
        ":set mouse true"
      ];
    };

    languages = {
      language-server.basedpyright.config.basedpyright = {
        # Ruff owns import organization and formatting.
        disableOrganizeImports = true;
        analysis = basedpyrightAnalysis;
      };
      language-server.ruff = {
        command = "ruff";
        args = [ "server" ];
        config.settings = ruffSettings;
      };

      language = [
        {
          name = "nix";
          language-servers = [ "nixd" ];
          formatter.command = "nixfmt";
          auto-format = true;
        }
        {
          name = "python";
          language-servers = [
            "basedpyright"
            "ruff"
          ];
          auto-format = true;
        }
      ];
    };
  };
}
