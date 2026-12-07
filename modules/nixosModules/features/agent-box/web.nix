# The web interface to the agent box: the Prometheus gateway and a hosted worker, both inside the
# box, so nothing new crosses its isolation. The host only forwards a loopback port to the gateway
# (host.nix). Her always-on body stays the `agent-harness` daemon; this is where you talk to her.
{
  flake.nixosModules.agentBoxGuestWeb =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        concatStringsSep
        escapeShellArgs
        getExe
        hasPrefix
        mkEnableOption
        mkIf
        mkOption
        types
        ;

      cfg = config.agentBoxGuest;
      inherit (cfg) web;

      exe = getExe cfg.harness.package;
      dir = "${cfg.stateDir}/state/web";
      socket = "${dir}/worker.sock";

      gatewayFile = (pkgs.formats.toml { }).generate "agent-web.toml" {
        server = {
          listen = "0.0.0.0:${toString web.port}";
          public_url = web.publicUrl;
          contact = web.person.display;
          state_dir = "${dir}/gateway";
          # The page is opened over plain HTTP on this machine's own loopback.
          insecure_cookies = hasPrefix "http://" web.publicUrl;
        };

        # Only the meter reads these: what a chat costs against the monthly allowance below.
        model = {
          id = "agent/${cfg.llm.model}";
          price = {
            inherit (web.price) input output;
          };
        };

        # The gateway insists on a provider for the model it bills. The worker here has its own key
        # and network, so nothing is routed through it; the entry only has to be true.
        provider = [
          {
            name = "agent";
            upstream = cfg.llm.baseUrl;
            key_file = cfg.contract.AGENT_LLM_API_KEY_FILE;
          }
        ];

        person = [
          {
            inherit (web.person) name display email;
            role = "admin";
            inherit socket;
            egress_dir = "${dir}/egress";
            monthly_budget_usd = web.monthlyBudgetUsd;
          }
        ];
      };

      unit = {
        wantedBy = [ "multi-user.target" ];
        after = [ "agent-credentials.service" ];
        requires = [ "agent-credentials.service" ];
        path = [ cfg.harness.package ];
        environment = cfg.contract // cfg.harness.environment;
      };

      serviceConfig = {
        User = cfg.user;
        WorkingDirectory = cfg.contract.AGENT_WORKSPACE;
        Restart = "always";
        RestartSec = "5s";
        UMask = "0077";
      };
    in
    {
      options.agentBoxGuest.web = {
        enable = mkEnableOption "the web interface: a gateway and a hosted worker inside the box";

        port = mkOption {
          type = types.port;
          default = 8085;
          description = "Port the gateway listens on inside the box. The host forwards its loopback to it.";
        };

        publicUrl = mkOption {
          type = types.str;
          default = "http://localhost:${toString web.port}";
          defaultText = lib.literalExpression ''"http://localhost:''${port}"'';
          description = "The address the page is opened at, which sign-in and passkeys are bound to.";
        };

        person = {
          name = mkOption {
            type = types.strMatching "[a-z0-9-]+";
            default = "operator";
            description = "The handle of the one person who may sign in.";
          };

          display = mkOption {
            type = types.str;
            default = "Operator";
            description = "How the page greets them.";
          };

          email = mkOption {
            type = types.str;
            default = "operator@agentbox.local";
            description = "What they type with their password. Nothing is ever sent to it.";
          };
        };

        tools = mkOption {
          type = types.listOf types.str;
          default = [
            "read"
            "grep"
            "glob"
            "edit"
            "write"
            "bash"
            "web_search"
            "web_fetch"
            "get_search_content"
            "todo"
            "remember"
            "forget"
            # Hers: the main agent's window onto her, and what her wakes use.
            "companion"
            "say"
            "note"
            "next_check"
            "screen"
          ];
          description = ''
            The tools a web chat may use. A hosted session names its tools; anything that needs
            approval is asked in the page. The last four belong to the companion.
          '';
        };

        monthlyBudgetUsd = mkOption {
          type = types.float;
          default = 1000.0;
          description = "The meter's monthly allowance for the one person. High, because the box has its own cap (the rice).";
        };

        price = {
          input = mkOption {
            type = types.float;
            default = 0.3;
            description = "US dollars per million input tokens, for the meter only.";
          };

          output = mkOption {
            type = types.float;
            default = 1.2;
            description = "US dollars per million output tokens, for the meter only.";
          };
        };
      };

      config = mkIf web.enable {
        assertions = [
          {
            assertion = cfg.llm.enable && cfg.harness.package != null;
            message = "agentBoxGuest.web needs agentBoxGuest.llm.enable, which provides the Prometheus it runs.";
          }
        ];

        # What `just agent-web-invite` points the gateway's command line at.
        environment.etc."agent-web/gateway.toml".source = gatewayFile;

        # The host can reach the box's address and nothing else can: the veth link is the only
        # interface, and the host's own rules keep the box from starting anything toward it.
        networking.firewall.allowedTCPPorts = [ web.port ];

        systemd = {
          tmpfiles.rules = [
            "d ${dir} 0700 ${cfg.user} ${cfg.user} -"
            "d ${dir}/egress 0700 ${cfg.user} ${cfg.user} -"
          ];

          services = {
            agent-web-worker = unit // {
              description = "Agent box web worker (a hosted Prometheus)";
              serviceConfig = serviceConfig // {
                ExecStart = escapeShellArgs [
                  exe
                  "serve"
                  "--empty"
                  "--hosted"
                  "--socket"
                  socket
                  "--allowed-tools"
                  (concatStringsSep "," web.tools)
                  "--permissions"
                  "workspace-write"
                  "--max-tokens"
                  (toString cfg.llm.maxTokens)
                ];
              };
            };

            agent-web = unit // {
              description = "Agent box web gateway";
              after = unit.after ++ [ "agent-web-worker.service" ];
              wants = [ "agent-web-worker.service" ];
              serviceConfig = serviceConfig // {
                ExecStart = escapeShellArgs [
                  exe
                  "web"
                  "serve"
                  "--config"
                  gatewayFile
                ];
              };
            };
          };
        };
      };
    };
}
