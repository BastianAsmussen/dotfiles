{ inputs, ... }:
{
  flake.homeModules.prometheus =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      packages = inputs.prometheus.packages.${pkgs.stdenv.hostPlatform.system};
    in
    {
      options.prometheus.desktop = lib.mkEnableOption "Prometheus's native window (`prometheus --ui`), its menu entry and its icon, in place of the terminal-only build";

      config = {
        home.packages = [
          (if config.prometheus.desktop then packages.prometheus-desktop else packages.default)
        ];

        home.sessionVariables.PROMETHEUS_COMPANION = "1";

        persistence = {
          directories = [ ".local/state/prometheus" ];
          directoriesWithMode.".config/prometheus" = "0700";

          cache.directories = [ ".cache/prometheus-plan-check" ];
        };
      };
    };
}
