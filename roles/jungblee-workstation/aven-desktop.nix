{ pkgs }:
let
  version = "0.1.56";
  runtimeLibs = with pkgs; [
    fontconfig
    freetype
    libGL
    libxcb
    libxkbcommon
    stdenv.cc.cc.lib
    vulkan-loader
    wayland
  ];
in
pkgs.stdenv.mkDerivation {
  pname = "aven-desktop";
  inherit version;

  src = pkgs.fetchurl {
    url = "https://github.com/raine/aven/releases/download/v${version}/aven-desktop-linux-amd64.tar.gz";
    hash = "sha256-Hg1xQB2DmtL0DObchSxtJ49ABHNdPUR073dhdzKU4/c=";
  };

  nativeBuildInputs = [
    pkgs.autoPatchelfHook
  ];

  buildInputs = runtimeLibs;

  # GPUI dlopens Wayland, Vulkan, and EGL libraries at runtime; tell
  # autoPatchelfHook to retain them and /run/opengl-driver/lib in RUNPATH.
  runtimeDependencies = runtimeLibs;
  appendRunpaths = [ "${pkgs.addDriverRunpath.driverLink}/lib" ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 aven "$out/bin/aven"
    install -Dm644 share/applications/fi.zendit.Aven.desktop \
      "$out/share/applications/fi.zendit.Aven.desktop"
    substituteInPlace "$out/share/applications/fi.zendit.Aven.desktop" \
      --replace-fail "TryExec=aven" "TryExec=$out/bin/aven" \
      --replace-fail "Exec=aven" "Exec=$out/bin/aven"
    cp -r share/icons "$out/share/"
    runHook postInstall
  '';

  meta = {
    description = "Aven Desktop (GPUI) with embedded CLI, TUI, and MCP server";
    homepage = "https://aventasks.dev";
    license = pkgs.lib.licenses.mit;
    mainProgram = "aven";
    platforms = [ "x86_64-linux" ];
  };
}
