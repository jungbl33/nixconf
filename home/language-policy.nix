let
  pythonLineLength = 79;

  # Personal fallback for loose Python files. A project's pyproject.toml
  # remains authoritative for its checking contract (`[tool.ty]` and `[tool.ruff]`).
  # Division of labor:
  # - ty owns type safety, unresolved/possibly-missing checks, unawaited
  #   coroutines, ignore-comment validity, completions, and Python folding.
  # - Ruff owns annotation presence (ANN), docstrings (D), lint/security/
  #   complexity rules, formatting, and import organization.
  tySettings = {
    diagnosticMode = "workspace";
    configuration.rules = {
      # Promote high-signal safety checks from ty's default ignore/warn.
      possibly-missing-attribute = "error";
      possibly-missing-import = "error";
      possibly-unresolved-reference = "error";
      possibly-missing-implicit-call = "error";
      possibly-missing-submodule = "error";
      unused-awaitable = "error";
      invalid-ignore-comment = "error";
      ignore-comment-unknown-rule = "error";
      division-by-zero = "warn";
    };
  };

  ruffSettings = {
    lineLength = pythonLineLength;
    configuration = {
      lint = {
        pycodestyle."max-doc-length" = pythonLineLength;
        pydocstyle.convention = "google";
      };
    };
    lint = {
      enable = true;
      preview = true;
      extendSelect = [
        "ANN"
        "A"
        "B007"
        "B011"
        "B904"
        "B905"
        "C901"
        "D"
        "E"
        "N"
        "PGH003"
        "PGH004"
        "RET502"
        "RET503"
        "RET505"
        "RET506"
        "RET507"
        "RET508"
        "RUF102"
        "RUF103"
        "RUF104"
        "PERF401"
        "PERF403"
        "PTH"
        "S"
        "W"
        "F"
      ];
    };
  };
in
{
  # Shared Nix and Python language tools that execute on whichever host owns
  # the buffer (Helix, local Zed, CLI, and Zed Remote on Orion).
  sharedLanguageTools =
    pkgs: with pkgs; [
      nixd
      nixfmt
      ruff
      ty
    ];

  inherit ruffSettings tySettings;

  # Helix language/LSP document derived from the same checking contract as Zed.
  helixLanguages = {
    language-server.ty = {
      command = "ty";
      args = [ "server" ];
      config = tySettings;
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
          "ty"
          "ruff"
        ];
        auto-format = true;
      }
    ];
  };
}
