# Temporary local package for Bulwark 1.26.1 (Stalwart 1.x support + 2026-12-27
# security fixes) until nixpkgs's pinned Bulwark 1.14.2 (Stalwart 0.16 only) is
# updated upstream (NixOS/nixpkgs#574920).
{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  google-fonts,
  nodejs,
  stdenv,
}:
buildNpmPackage (finalAttrs: {
  pname = "bulwark";
  version = "1.26.1";

  src = fetchFromGitHub {
    owner = "bulwarkmail";
    repo = "webmail";
    tag = finalAttrs.version;
    hash = "sha256-/ajTV3mUhaQuTzEJ58dWd3G7nksugLFANuCmG6vl7Pc=";
    leaveDotGit = true;
    postFetch = ''
      cd "$out"
      git rev-parse --short HEAD > "$out/COMMIT"
      find "$out" -name .git -print0 | xargs -0 rm -rf
    '';
  };
  npmDepsHash = "sha256-wTX8EEmdpFAncSsPm9h4nX9Xx8IYHBTWnj3IeTbSr9k=";

  strictDeps = true;

  patches = [ ./bulwark-localfont.patch ];

  configurePhase = ''
    runHook preConfigure

    mkdir -p app/fonts
    cp "${
      google-fonts.override { fonts = [ "HankenGrotesk" ]; }
    }/share/fonts/truetype/HankenGrotesk[wght].ttf" app/fonts/HankenGrotesk.ttf

    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild

    node scripts/copy-pdfjs-data.mjs
    node scripts/build-pst-worker.mjs
    node scripts/build-store-worker.mjs
    node scripts/build-plugin-sandbox.mjs
    NODE_OPTIONS="--max-old-space-size=4096" NEXT_TELEMETRY_DISABLED=1 GIT_COMMIT="$(cat COMMIT)" node_modules/.bin/next build --webpack

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -R .next/standalone/. "$out/"
    cp -R public "$out/public"
    cp -R .next/static "$out/.next/static"

    makeWrapper ${nodejs}/bin/node "$out/bin/bulwark" \
      --add-flags "$out/server.js" \
      --set NODE_ENV production \
      --set NEXT_TELEMETRY_DISABLED 1

    runHook postInstall
  '';

  postInstall = ''
    # sharp selects its native binary by libc; strip the unused libc copies.
    rm -rf "$out"/node_modules/@img/*-${if stdenv.hostPlatform.isMusl then "linux" else "linuxmusl"}-*
  '';

  __structuredAttrs = true;

  meta = {
    description = "Modern, self-hosted webmail client for Stalwart Mail Server";
    homepage = "https://bulwarkmail.org";
    license = lib.licenses.agpl3Only;
    mainProgram = "bulwark";
  };
})
