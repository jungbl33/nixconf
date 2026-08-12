{ lib, pkgs, ... }:
let
  # This is the personal fallback for loose Python files. A project's
  # pyproject.toml remains authoritative for its actual checking contract.
  basedpyrightAnalysis = {
    autoImportCompletions = true;
    diagnosticMode = "workspace";
    typeCheckingMode = "all";
  };
  # Every command in one Helix process is spawned by the same parent. Its PID
  # gives the Yazi chooser a private rendezvous path without persistent state.
  helixYaziChooserPath = "$XDG_RUNTIME_DIR/helix-yazi-$PPID";
in
{
  # These tools execute on the host that owns the buffer. Keep them in the
  # shared user PATH so Helix, local Zed, CLI use, and Zed Remote on Orion all
  # resolve the same Nix-packaged implementations.
  home.packages = with pkgs; [
    basedpyright
    nixd
    nixfmt
    ruff
    ty
  ];

  programs = {
    helix = {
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

    # Zed Remote reads the remote host's main settings, not Torvalds's. The
    # shared capsule therefore owns only the language/runtime half on both
    # hosts. A workstation module supplies the concrete graphical package.
    zed-editor = {
      enable = true;
      package = lib.mkDefault null;
      mutableUserSettings = true;

      userSettings = {
        languages = {
          Nix = {
            language_servers = [
              "nixd"
              "!nil"
            ];
            formatter.external = {
              command = "nixfmt";
              arguments = [ ];
            };
            format_on_save = "on";
          };

          Python = {
            document_folding_ranges = "on";
            language_servers = [
              "basedpyright"
              "python-autodoc-lsp"
              "ruff"
              "ty"
            ];
            formatter.language_server.name = "ruff";
            format_on_save = "on";
          };
        };

        lsp = {
          # Zed serializes this as one literal dotted JSON key. Helix needs the
          # nested form above, so only the semantic value is shared.
          basedpyright.settings."basedpyright.analysis" = basedpyrightAnalysis;

          # BasedPyright remains the diagnostic authority. ty diagnostics stay
          # off while Zed consumes its services, including docstring folding.
          ty.settings.diagnosticMode = "off";
        };
      };
    };
  };
}
