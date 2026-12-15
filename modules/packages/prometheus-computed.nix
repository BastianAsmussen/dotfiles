{
  inputs,
  ...
}:
{
  perSystem =
    {
      pkgs,
      ...
    }:
    let
      # Start from the upstream harness build, whose filtered source and asset patch already carry
      # the compute crate, and swap the built binary to the compute service.
      upstream = inputs.prometheus.packages.${pkgs.stdenv.hostPlatform.system}.prometheus;
    in
    {
      packages.prometheus-computed = upstream.overrideAttrs (old: {
        pname = "prometheus-computed";
        cargoBuildFlags = [
          "-p"
          "prometheus-compute"
        ];
        postInstall = "";
        meta = old.meta // {
          description = "Prometheus compute sharing: an orchestrator and worker nodes";
          mainProgram = "prometheus-computed";
        };
      });
    };
}
