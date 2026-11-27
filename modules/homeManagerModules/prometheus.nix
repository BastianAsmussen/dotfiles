{ inputs, ... }: {
  flake.homeModules.prometheus = { pkgs, ... }: {
    home.packages = [ inputs.prometheus.packages.${pkgs.stdenv.hostPlatform.system}.default ];

    persistence = {
      directories = [ ".local/state/prometheus" ];
      directoriesWithMode.".config/prometheus" = "0700";

      cache.directories = [ ".cache/prometheus-plan-check" ];
    };
  };
}
