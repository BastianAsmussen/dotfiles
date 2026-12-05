{ inputs, withSystem, ... }:
{
  # The Prometheus datasource service, served at https://<domain>/data.
  flake.nixosModules.prometheusData =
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

      cfg = config.prometheusData;

      # A host that only runs closures built elsewhere gets the aarch64 binary cross-compiled on
      # x86_64, as the Covenant does, rather than built under emulation.
      crossPackage = withSystem "x86_64-linux" (
        { pkgs, ... }:
        (pkgs.pkgsCross.aarch64-multiplatform.extend inputs.prometheus.overlays.default).prometheus-datad
      );
    in
    {
      imports = [ inputs.prometheus.nixosModules.prometheus-datad ];

      options.prometheusData = {
        enable = mkEnableOption "the Prometheus datasource service and its public route";

        domain = mkOption {
          type = types.str;
          default = "prometheus.asmussen.tech";
          description = "Name the service is served on, under /data.";
        };
      };

      config = mkIf cfg.enable {
        services.prometheus-datad = {
          enable = true;
          package = mkIf (pkgs.stdenv.hostPlatform.system == "aarch64-linux") crossPackage;

          settings.collect.contact = "contact@asmussen.tech";

          # People's `[[token]]` entries, as `prometheus-datad token <person>` prints them; and the
          # upstream keys, as `NAME=value` lines (docs/datasource.md in the prometheus repository).
          tokenFiles = [ config.sops.secrets."prometheus-data/tokens".path ];
          environmentFile = config.sops.secrets."prometheus-data/env".path;
        };

        sops.secrets = {
          "prometheus-data/tokens".restartUnits = [ "prometheus-datad.service" ];
          "prometheus-data/env".restartUnits = [ "prometheus-datad.service" ];
        };

        # The root is a tmpfs: the database has to survive a reboot.
        persistence.directories = [
          {
            directory = "/var/lib/postgresql";
            user = "postgres";
            group = "postgres";
          }
        ];

        services.caddy.virtualHosts.${cfg.domain}.extraConfig = ''
          import hsts

          handle_path /data/* {
            reverse_proxy ${config.services.prometheus-datad.listen}
          }

          # The rest of the host belongs to whatever else is served here.
          handle {
            respond 404
          }
        '';
      };
    };
}
