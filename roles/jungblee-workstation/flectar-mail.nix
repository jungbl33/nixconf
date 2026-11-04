{ pkgs }:
let
  pname = "flectar-mail";
  version = "0.1.0-alpha.7";

  src = pkgs.fetchurl {
    url = "https://github.com/flectar/mail/releases/download/v${version}/flectar-mail-${version}-linux-x64.AppImage";
    hash = "sha256-mv8NNbwC5nqT06FEJiSh+wdCs4/abRyCxDzMGl7ySQA=";
  };

  appimageContents = pkgs.appimageTools.extract {
    inherit pname version src;
  };
in
pkgs.appimageTools.wrapType2 {
  inherit pname version src;

  extraPkgs =
    p: with p; [
      fontconfig
      freetype
      libGL
      libsecret
      libxkbcommon
      vulkan-loader
      wayland
    ];

  extraInstallCommands = ''
    desktop_src=""
    for candidate in \
      "${appimageContents}/usr/share/applications/com.flectar.mail.desktop" \
      "${appimageContents}/com.flectar.mail.desktop"
    do
      if [ -f "$candidate" ]; then
        desktop_src="$candidate"
        break
      fi
    done

    if [ -z "$desktop_src" ]; then
      echo "flectar-mail: expected com.flectar.mail.desktop inside extracted AppImage" >&2
      exit 1
    fi
    install -Dm644 "$desktop_src" "$out/share/applications/com.flectar.mail.desktop"
    substituteInPlace "$out/share/applications/com.flectar.mail.desktop" \
      --replace-fail "Exec=flectar-mail" "Exec=$out/bin/flectar-mail"
    sed -i '/^X-AppImage-/d' "$out/share/applications/com.flectar.mail.desktop"

    if [ -d "${appimageContents}/usr/share/icons" ]; then
      mkdir -p "$out/share"
      cp -r "${appimageContents}/usr/share/icons" "$out/share/"
    fi
    if [ -d "${appimageContents}/usr/share/metainfo" ]; then
      mkdir -p "$out/share"
      cp -r "${appimageContents}/usr/share/metainfo" "$out/share/"
    fi
  '';

  meta = {
    description = "Flectar Mail native Rust email client (alpha AppImage wrapper)";
    homepage = "https://flectar.com/mail/";
    license = pkgs.lib.licenses.agpl3Only;
    mainProgram = "flectar-mail";
    platforms = [ "x86_64-linux" ];
  };
}
