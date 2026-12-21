{
  perSystem =
    { lib, pkgs, ... }:
    let
      src = pkgs.fetchFromGitHub {
        owner = "FahadAlAlawi";
        repo = "basalt-RTX40";
        rev = "3ca4ff4d7b9485968c6358879c3960658f11991c";
        hash = "sha256-QPhJq8ViNbn0PzgO9Km8CYGwxxmONpHc9jMXFsD+i6w=";
      };

      version = lib.strings.removePrefix "Basalt-RTX40-" (
        lib.strings.trim (builtins.readFile (src + "/version-rtx40.txt"))
      );

      cuda = pkgs.cudaPackages;

      pythonEnv = pkgs.python312.withPackages (
        ps: with ps; [
          numpy
          jinja2
          markupsafe
          regex
          pyyaml
          tqdm
          pillow
          pypdf
          psutil
        ]
      );

      engine = pkgs.stdenv.mkDerivation {
        pname = "basalt-rtx40";
        inherit version src;

        nativeBuildInputs = [
          pkgs.cmake
          pkgs.ninja
          cuda.cuda_nvcc
        ];

        buildInputs = [
          cuda.cuda_cudart
          cuda.libcublas
        ];

        # The build refuses anything but sm_89 and requires every model to be named explicitly.
        cmakeFlags = [
          "-DBASALT_MODELS=all"
          "-DBASALT_PYTHON_ENV=OFF"
          "-DBASALT_CUDA_RUNPATH=OFF"
          "-DCMAKE_CUDA_ARCHITECTURES=89"
        ];

        # The project has no install rules; its binaries land in the source tree's bin/. The cmake
        # hook leaves the working directory in build/, so the source tree is named explicitly.
        installPhase = ''
          runHook preInstall
          mkdir -p $out/bin
          cp "$NIX_BUILD_TOP"/source/bin/* $out/bin/
          runHook postInstall
        '';

        meta = {
          description = "Basalt inference engine for NVIDIA Ada (sm_89) GPUs";
          homepage = "https://github.com/FahadAlAlawi/basalt-RTX40";
          license = lib.licenses.mit;
          platforms = lib.platforms.linux;
          mainProgram = "basalt";
        };
      };
    in
    {
      packages.basalt-rtx40 =
        pkgs.runCommand "basalt-rtx40-${version}"
          {
            meta = engine.meta // {
              mainProgram = "basalt";
            };
          }
          ''
            mkdir -p $out

            # The engine takes the directory above bin/ as its install root, chdirs into it and finds
            # serve/, tools/, data/ and .venv there, so the binaries must sit at $out/bin for real: a
            # wrapper script would leave /proc/self/exe pointing into the engine's own derivation.
            mkdir -p $out/bin
            cp ${engine}/bin/* $out/bin/

            cp -r ${src}/serve ${src}/tools ${src}/data ${src}/docs $out/
            install -m 0644 ${src}/pyproject.toml ${src}/uv.lock ${src}/LICENSE ${src}/THIRD_PARTY_LICENSES $out/
            echo "${version}" > $out/version-rtx40.txt

            # `basalt serve` runs `$root/.venv/bin/python -m serve.server` from the install root and falls
            # back to PATH when that is missing, so give it the withPackages interpreter under that name.
            mkdir -p $out/.venv/bin
            ln -s ${pythonEnv}/bin/python $out/.venv/bin/python
          '';
    };
}
