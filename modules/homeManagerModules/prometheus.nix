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

        # The host orchestrator's caller key, when this host runs one. Absent elsewhere.
        xdg.configFile."fish/conf.d/prometheus-compute.fish".text = ''
          if test -r /var/lib/prometheus-computed/apikey
              set -gx COMPUTE_API_KEY (string trim -- (cat /var/lib/prometheus-computed/apikey))
          end
        '';

        persistence = {
          directories = [ ".local/state/prometheus" ];
          directoriesWithMode.".config/prometheus" = "0700";

          cache.directories = [ ".cache/prometheus-plan-check" ];
        };
      };
    };
}
