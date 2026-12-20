{
  perSystem =
    { pkgs, lib, ... }:
    let
      version = "2.0.0";
      nvVersion = "610.43.03";

      src = pkgs.fetchFromGitHub {
        owner = "Zagitta";
        repo = "gpu-unlock";
        rev = "7eb51bccae0a0b7e599e084d971170e9a1e82d0c";
        hash = "sha256-1KD/J1S1uyI5GGoTwQ1cU/sXeEKlG54exSvi6U+j73M=";
      };

      nvidiaSource = pkgs.fetchurl {
        url = "https://download.nvidia.com/XFree86/NVIDIA-kernel-module-source/NVIDIA-kernel-module-source-${nvVersion}.tar.xz";
        hash = "sha256-fhGJI8eiPtw2EU1jJzpG4+BOmvmGlaQiA+esLf6fwdw=";
      };

      nvidiaInstaller = pkgs.fetchurl {
        url = "https://download.nvidia.com/XFree86/Linux-x86_64/${nvVersion}/NVIDIA-Linux-x86_64-${nvVersion}-no-compat32.run";
        hash = "sha256-4IRFHbcwpt8p09dPZVdJxNI248lF99lLUgXoQxj+L5A=";
      };

      firmware = pkgs.stdenvNoCC.mkDerivation {
        pname = "gpu-unlock-firmware";
        inherit version;

        dontUnpack = true;
        nativeBuildInputs = [
          pkgs.python3
          pkgs.zstd
        ];

        buildPhase = ''
          runHook preBuild

          mkdir -p assets
          python3 ${src}/firmware/extract_gsp.py ${nvidiaInstaller} assets
          tar -xf ${nvidiaSource} -C .
          python3 ${src}/firmware/extract_boot_assets.py \
            "NVIDIA-kernel-module-source-${nvVersion}" assets

          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall

          mkdir -p "$out/lib/firmware/gpu-unlock/${nvVersion}"
          install -m644 assets/*.bin "$out/lib/firmware/gpu-unlock/${nvVersion}/"

          mkdir -p "$out/share/doc/gpu-unlock-firmware"
          install -m644 assets/NVIDIA-LICENSE ${src}/firmware/NOTICE.md \
            "$out/share/doc/gpu-unlock-firmware/"

          runHook postInstall
        '';

        meta = {
          description = "Pinned NVIDIA ${nvVersion} firmware generated for gpu-unlock";
          homepage = "https://github.com/Zagitta/gpu-unlock";
          license = lib.licenses.unfree;
          platforms = [ "x86_64-linux" ];
        };
      };

      module = pkgs.linuxPackages_latest.callPackage (
        {
          stdenv,
          kernel,
          kernelModuleMakeFlags,
        }:
        stdenv.mkDerivation {
          pname = "gpu-unlock";
          version = "${version}-${kernel.version}";
          inherit src;

          nativeBuildInputs = kernel.moduleBuildDependencies;
          hardeningDisable = [ "pic" ];
          dontStrip = true;

          makeFlags = kernelModuleMakeFlags ++ [
            "-C"
            "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
            "M=$(PWD)/kernel/gpu_unlock"
            "INSTALL_MOD_PATH=${placeholder "out"}"
            "INSTALL_MOD_DIR=extra"
          ];

          buildTargets = [ "modules" ];
          installTargets = [ "modules_install" ];

          meta = {
            description = "Unlocks full tensor-core throughput on NVIDIA GeForce RTX 20/30/40 GPUs before the driver binds";
            homepage = "https://github.com/Zagitta/gpu-unlock";
            license = lib.licenses.gpl2Only;
            platforms = [ "x86_64-linux" ];
          };
        }
      ) { };
    in
    {
      # The NVIDIA driver source and installer are x86_64-only, so the module and firmware only
      # exist on that platform; keeping them out of the package set stops `flake check --all-systems`
      # from trying to evaluate them on aarch64.
      packages = lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
        gpu-unlock = module;
        gpu-unlock-firmware = firmware;
      };
    };
}
