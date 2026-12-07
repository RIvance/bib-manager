{ lib, stdenv, fetchurl, patchelf, zstd }:

let
  version = lib.removePrefix "leanprover/lean4:v" (lib.trim (builtins.readFile ../lean-toolchain));
  releases = {
    x86_64-linux = {
      platform = "linux";
      hash = "sha256-K3qx7YuS0uar+vQTRII7UQBk28nAJgysc+tJarLepus=";
    };
    aarch64-linux = {
      platform = "linux_aarch64";
      hash = "sha256-NUcZmBUhke+AlBjOW/Yfj8XyCeXjvgW0i9xJSf2z5yY=";
    };
  };
  release = releases.${stdenv.hostPlatform.system};
in
stdenv.mkDerivation {
  pname = "lean-toolchain";
  inherit version;
  src = fetchurl {
    url = "https://github.com/leanprover/lean4/releases/download/v${version}/lean-${version}-${release.platform}.tar.zst";
    inherit (release) hash;
  };
  nativeBuildInputs = [ patchelf zstd ];
  dontBuild = true;
  dontConfigure = true;
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -a . "$out/"
    chmod -R u+w "$out/bin"
    for program in "$out"/bin/*; do
      if patchelf --print-interpreter "$program" >/dev/null 2>&1; then
        patchelf --set-interpreter "$(cat "$NIX_CC/nix-support/dynamic-linker")" "$program"
      fi
    done
    runHook postInstall
  '';
}
