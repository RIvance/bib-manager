{
  description = "LeanRefs, a Lean 4 and GTK4 reference manager";

  inputs.nixpkgs.url = "https://channels.nixos.org/nixos-26.05/nixexprs.tar.xz";

  outputs = { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      forLinux = lib.genAttrs [ "x86_64-linux" "aarch64-linux" ];
    in {
      packages = forLinux (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          lean = pkgs.callPackage ./nix/lean.nix {};
        in {
          default = pkgs.stdenv.mkDerivation {
            pname = "leanrefs";
            version = (builtins.fromTOML (builtins.readFile ./lakefile.toml)).version;
            src = lib.cleanSourceWith {
              src = lib.cleanSource ./.;
              filter = path: type:
                !(builtins.elem (baseNameOf path) [ ".lake" "build" "target" "result" ])
                && !(lib.hasSuffix ".hash" path);
            };

            nativeBuildInputs = [
              lean pkgs.cargo pkgs.rustc pkgs.pkg-config
              pkgs.rustPlatform.cargoSetupHook pkgs.wrapGAppsHook4
            ];
            buildInputs = [ pkgs.gtk4 pkgs.sqlite ];
            cargoRoot = "native/biblatex";
            cargoDeps = pkgs.rustPlatform.importCargoLock {
              lockFile = ./native/biblatex/Cargo.lock;
            };

            doCheck = true;
            nativeCheckInputs = [ pkgs.xvfb-run ];
            checkPhase = ''
              runHook preCheck
              export XDG_CACHE_HOME="$TMPDIR/cache"
              make test
              cargo test --offline --locked --manifest-path native/biblatex/Cargo.toml
              GDK_BACKEND=x11 GSK_RENDERER=cairo GTK_A11Y=none xvfb-run -a .lake/build/bin/checks --gtk
              runHook postCheck
            '';

            installPhase = ''
              runHook preInstall
              install -Dm755 .lake/build/bin/leanrefs "$out/bin/leanrefs"
              install -Dm644 native/biblatex/LICENSE "$out/share/licenses/leanrefs/biblatex"
              runHook postInstall
            '';
            meta.mainProgram = "leanrefs";
          };
        });

      devShells = forLinux (system: {
        default = nixpkgs.legacyPackages.${system}.mkShell {
          inputsFrom = [ self.packages.${system}.default ];
          LEAN_CC = "cc";
        };
      });

      checks = forLinux (system: { inherit (self.packages.${system}) default; });
    };
}
