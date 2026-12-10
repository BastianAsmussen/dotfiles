{ inputs, withSystem, ... }:
{
  # Prometheus-chan's Discord bot: one room and its threads, on the cheap model, with web and
  # memory as her only tools. It only dials out, so there is no vhost and no open port.
  flake.nixosModules.prometheusDiscord =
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

      cfg = config.prometheusDiscord;

      # A host that only runs closures built elsewhere gets the aarch64 binaries cross-compiled on
      # x86_64, as the Covenant and the datasource do, rather than built under emulation.
      cross = withSystem "x86_64-linux" (
        { pkgs, ... }: pkgs.pkgsCross.aarch64-multiplatform.extend inputs.prometheus.overlays.default
      );
      aarch64 = pkgs.stdenv.hostPlatform.system == "aarch64-linux";
    in
    {
      # Absent from a `prometheus` input that predates the bot, so the host still evaluates (the
      # bot off) until the input is updated; enabling it before then fails on the missing options.
      imports = lib.optional (
        inputs.prometheus.nixosModules ? prometheus-discord
      ) inputs.prometheus.nixosModules.prometheus-discord;

      options.prometheusDiscord = {
        enable = mkEnableOption "Prometheus-chan's Discord bot";

        guildId = mkOption {
          type = types.ints.positive;
          description = "The Discord server she lives in (Developer Mode, right-click the server, Copy Server ID).";
        };

        channelId = mkOption {
          type = types.ints.positive;
          description = "Her room: the channel, and the threads under it, she talks in.";
        };

        masterIds = mkOption {
          type = types.nonEmptyListOf types.ints.positive;
          description = "Discord user ids that are Master. A nickname proves nothing; only the id counts.";
        };
      };

      config = mkIf cfg.enable {
        services.prometheus-discord = {
          enable = true;
          package = mkIf aarch64 cross.prometheus-discord;
          harnessPackage = mkIf aarch64 cross.prometheus;
          inherit (cfg) guildId channelId masterIds;

          tokenFile = config.sops.secrets."prometheus-discord/token".path;
          llm.keyFile = config.sops.secrets."prometheus-discord/llm-key".path;
          # systemd-resolved's stub, which `dns.nix` configures on this host.
          dnsAddresses = [ "127.0.0.53" ];
        };

        sops.secrets = {
          "prometheus-discord/token".restartUnits = [ "prometheus-discord.service" ];
          "prometheus-discord/llm-key".restartUnits = [ "prometheus-discord.service" ];
        };

        # Her conversations, memory and state: the root is a tmpfs.
        persistence.directories = [ "/var/lib/private/prometheus-discord" ];
      };
    };
}
