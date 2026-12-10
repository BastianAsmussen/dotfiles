{
  flake.nixosModules.gpuUnlock =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        mkEnableOption
        mkIf
        mkOption
        types
        ;

      cfg = config.gpuUnlock;

      package = pkgs.gpu-unlock.override {
        inherit (config.boot.kernelPackages)
          kernel
          stdenv
          kernelModuleMakeFlags
          ;
      };
    in
    {
      options.gpuUnlock = {
        enable = mkEnableOption "the gpu-unlock kernel module for NVIDIA GeForce tensor cores";

        targets = mkOption {
          type = types.str;
          default = "all";
          description = ''
            Cards to unlock: `all` for every supported unbound card, or a comma-separated list of
            PCI addresses as `lspci -D` prints them.
          '';
        };
      };

      config = mkIf cfg.enable {
        boot = {
          extraModulePackages = [ package ];
          initrd.kernelModules = [ "gpu_unlock" ];
          kernelParams = [ "gpu_unlock.targets=${cfg.targets}" ];
        };

        hardware.firmware = [ pkgs.gpu-unlock-firmware ];
      };
    };
}
