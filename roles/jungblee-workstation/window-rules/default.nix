{
  pkgs,
  cosmicSource,
  niriPackage ? pkgs.niri,
}:
let
  python = pkgs.python3.withPackages (ps: [
    ps.lark
    ps.kdl-py
  ]);
in
pkgs.runCommand "niri-community-window-rules"
  {
    nativeBuildInputs = [
      python
      niriPackage
    ];
    meta.license = pkgs.lib.licenses.gpl3Only;
  }
  ''
    export PYTHONDONTWRITEBYTECODE=1
    python ${./.}/test.py

    mkdir -p "$out"
    cp ${cosmicSource}/data/tiling-exceptions.ron "$out/source.ron"
    cp ${cosmicSource}/LICENSE "$out/LICENSE"
    python ${./.}/convert.py "$out/source.ron" > "$out/rules.kdl"
    niri validate --config "$out/rules.kdl"
  ''
