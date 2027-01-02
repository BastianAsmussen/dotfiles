{ inputs, withSystem, ... }:
{
  # The Prometheus launch site, served at https://<domain>/ on eta; /data stays the datasource's.
  flake.nixosModules.prometheusWeb =
    {
      config,
      lib,
      ...
    }:
    let
      inherit (lib)
        mkEnableOption
        mkIf
        mkOption
        types
        ;

      cfg = config.prometheusWeb;

      # The Prometheus launch site, built for eta on x86_64.
      site = withSystem "x86_64-linux" (
        { pkgs, ... }: inputs.prometheus-web.packages.${pkgs.stdenv.hostPlatform.system}.default
      );
    in
    {
      options.prometheusWeb = {
        enable = mkEnableOption "the Prometheus launch site on eta";

        domain = mkOption {
          type = types.str;
          default = "prometheus.asmussen.tech";
          description = "Name the site is served on.";
        };

        package = mkOption {
          type = types.package;
          default = site;
          defaultText = lib.literalExpression "inputs.prometheus-web.packages.\${system}.default";
          description = "Static document root to serve.";
        };
      };

      config = mkIf cfg.enable {
        assertions = [
          {
            assertion = config.networking.hostName == "eta";
            message = "prometheusWeb only runs on eta; its /data belongs to the datasource on the same name.";
          }
        ];

        services.caddy.virtualHosts.${cfg.domain}.extraConfig = ''
          import hsts

          @site not path /data/*
          handle @site {
            root * ${cfg.package}
            file_server
          }
        '';
      };
    };
}
