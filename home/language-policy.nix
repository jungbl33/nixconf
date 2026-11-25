let
  pythonLineLength = 79;
in
{
  # This is the personal fallback for loose Python files. A project's
  # pyproject.toml remains authoritative for its actual checking contract.
  basedpyrightAnalysis = {
    autoImportCompletions = true;
    diagnosticMode = "workspace";
    # Keep these explicit instead of relying only on the selected ruleset:
    # function parameters must be annotated and unknown parameter/return
    # types must not be silently accepted.
    diagnosticSeverityOverrides = {
      reportImplicitOverride = "none";
      reportMissingParameterType = "error";
      reportUnknownParameterType = "error";
      reportReturnType = "error";
    };
    typeCheckingMode = "all";
  };
  ruffSettings = {
    # Ruff owns annotation presence and the hard line-length diagnostic;
    # BasedPyright owns compatibility and inference diagnostics.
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
}
