# Runs Prometheus as the agent box's persistent harness.
{ inputs, ... }:
{
  flake.nixosModules.agentBoxGuestPrometheus =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        escapeShellArg
        getExe
        getExe'
        mkDefault
        optional
        optionalAttrs
        optionalString
        ;

      cfg = config.agentBoxGuest;
      package = inputs.prometheus.packages.${pkgs.stdenv.hostPlatform.system}.default;
      socket = "${cfg.stateDir}/state/prometheus/serve.sock";

      inherit (cfg) companion;

      configFile = (pkgs.formats.toml { }).generate "prometheus-config.toml" (
        {
          model = "agent/${cfg.llm.model}";

          providers.agent = {
            api = "openai";
            base_url = cfg.llm.baseUrl;
            api_key_env = cfg.llm.apiKeyEnv;
            context_window = cfg.llm.contextWindow;
            models = [ cfg.llm.model ] ++ optional (companion.visionModel != null) companion.visionModel;
          };

          # Landlock otherwise denies access to the Nix daemon's Unix socket.
          tools.allow_sockets = [ "nix" ];
        }
        // optionalAttrs companion.enable {
          # She is on by this file and not by the environment, so the harness, its schedule and
          # `just agent-attach` all agree. The wake model is the box's own: one key, one bill.
          companion = {
            enabled = true;
            model = "agent/${cfg.llm.model}";
            # Her wakes think harder: most may still end in NO_REPLY.
            effort = "high";
            bridge_in = companion.bridgeIn;
            idle_after = companion.idleAfter;
            daily_rice = companion.dailyRice;
            inherit (companion) bridge voice write;
          }
          // optionalAttrs (companion.activeHours != null) { active_hours = companion.activeHours; }
          // optionalAttrs (companion.visionModel != null) {
            vision.model = "agent/${companion.visionModel}";
          };
        }
      );

      wrappedPackage = pkgs.writeShellScriptBin "prometheus" ''
        export PROMETHEUS_CONFIG=${escapeShellArg (toString configFile)}
        export XDG_STATE_HOME=${escapeShellArg "${cfg.stateDir}/state"}
        ${optionalString cfg.llm.enable ''
          export ${cfg.llm.apiKeyEnv}="$(${getExe' pkgs.coreutils "cat"} ${escapeShellArg cfg.contract.AGENT_LLM_API_KEY_FILE})"
        ''}
        ${optionalString cfg.searx.enable ''
          export SEARXNG_BASE_URL=${escapeShellArg cfg.contract.SEARXNG_URL}
        ''}
        exec ${getExe package} "$@"
      '';
    in
    {
      agentBoxGuest = {
        packages = optional cfg.llm.enable wrappedPackage;

        harness = {
          enable = mkDefault cfg.llm.enable;
          package = mkDefault wrappedPackage;
          command = mkDefault "${getExe wrappedPackage} serve --socket ${escapeShellArg socket} --max-tokens ${toString cfg.llm.maxTokens}";
          environment = {
            PROMETHEUS_CONFIG = toString configFile;
            XDG_STATE_HOME = "${cfg.stateDir}/state";
          }
          // optionalAttrs cfg.searx.enable {
            SEARXNG_BASE_URL = cfg.contract.SEARXNG_URL;
          };
        };
      };
    };
}
