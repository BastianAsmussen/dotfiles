{ self, ... }:
{
  # Prometheus compute sharing: an orchestrator serving an OpenAI-style endpoint in front of
  # workers, each running next to a local basalt (docs/compute.md in the prometheus repository).
  flake.nixosModules.prometheusComputed =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        escapeShellArg
        getExe
        literalExpression
        mkEnableOption
        mkIf
        mkMerge
        mkOption
        optional
        optionalAttrs
        toInt
        types
        ;

      cfg = config.prometheusComputed;

      stateDir = "/var/lib/prometheus-computed";
      certPath = "${stateDir}/cert.pem";
      keyPath = "${stateDir}/key.pem";
      tokenPath = "${stateDir}/token";
      apiKeyPath = "${stateDir}/apikey";

      orchestratorPort = toInt (lib.last (lib.splitString ":" cfg.orchestrator.listen));

      # Generate the certificate and secrets once, naming the files the worker instructions use.
      # The certificate is CA:FALSE because a worker pins it as the server certificate and refuses
      # one that claims to be an authority.
      secretsInit = pkgs.writeShellApplication {
        name = "prometheus-computed-secrets";
        runtimeInputs = with pkgs; [
          coreutils
          openssl
        ];
        text = ''
          set -euo pipefail
          umask 077
          dir=${escapeShellArg stateDir}

          if [ ! -s "$dir/token" ]; then
            head -c 32 /dev/urandom | base64 > "$dir/token"
          fi

          if [ ! -s "$dir/apikey" ]; then
            head -c 32 /dev/urandom | base64 > "$dir/apikey"
          fi

          if [ ! -s "$dir/key.pem" ] || [ ! -s "$dir/cert.pem" ]; then
            rm -f "$dir/key.pem" "$dir/cert.pem"
            openssl req -x509 -newkey rsa:2048 -nodes \
              -keyout "$dir/key.pem" -out "$dir/cert.pem" -days 365 \
              -subj "/CN=${cfg.serverName}" \
              -addext "subjectAltName=DNS:${cfg.serverName}" \
              -addext "basicConstraints=critical,CA:FALSE"
          fi

          chmod 0600 "$dir/cert.pem" "$dir/key.pem" "$dir/token" "$dir/apikey"
        '';
      };
    in
    {
      options.prometheusComputed = {
        enable = mkEnableOption "the Prometheus compute service";

        package = mkOption {
          type = types.package;
          default = self.packages.${pkgs.stdenv.hostPlatform.system}.prometheus-computed;
          defaultText = literalExpression "self.packages.\${system}.prometheus-computed";
          description = "The `prometheus-computed` binary to run.";
        };

        user = mkOption {
          type = types.str;
          default = config.preferences.user.name;
          description = "User the orchestrator and worker run as, owning the state directory.";
        };

        group = mkOption {
          type = types.str;
          default = config.prometheusComputed.user;
          description = "Group the orchestrator and worker run as.";
        };

        serverName = mkOption {
          type = types.str;
          default = "orchestrator.example";
          description = ''
            Name placed in the orchestrator certificate and the name workers pass as
            `--server-name`. The certificate is issued for this DNS name only.
          '';
        };

        orchestrator = {
          enable = mkEnableOption "the Prometheus compute orchestrator" // {
            default = true;
          };

          listen = mkOption {
            type = types.str;
            default = "0.0.0.0:7700";
            description = "Address and port workers connect to over TLS.";
          };

          http = mkOption {
            type = types.str;
            default = "127.0.0.1:7701";
            description = ''
              Address and port callers use for the OpenAI-style endpoint. Beyond loopback the
              generated API key file is required, and the module always passes it.
            '';
          };

          openFirewall = mkOption {
            type = types.bool;
            default = false;
            description = "Open the worker port in the host firewall.";
          };
        };

        worker = {
          enable = mkEnableOption "a Prometheus compute worker on this host";

          id = mkOption {
            type = types.str;
            default = config.networking.hostName;
            description = "Stable worker id, unique in the pool.";
          };

          connect = mkOption {
            type = types.str;
            default = "127.0.0.1:7700";
            description = "Orchestrator worker address as `host:port`.";
          };

          trustFile = mkOption {
            type = types.path;
            default = certPath;
            defaultText = literalExpression ''"${stateDir}/cert.pem"'';
            description = ''
              Certificate (or CA) the worker pins. Defaults to the certificate generated for the
              local orchestrator; a worker on another host copies the orchestrator's `cert.pem`.
            '';
          };

          tokenFile = mkOption {
            type = types.path;
            default = tokenPath;
            defaultText = literalExpression ''"${stateDir}/token"'';
            description = ''
              File whose first line is the shared pool secret. Defaults to the token generated for
              the local orchestrator; a worker on another host copies the orchestrator's `token`.
            '';
          };

          models = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "qwen4" ];
            description = "Model names this worker offers callers; required when the worker is enabled.";
          };

          slots = mkOption {
            type = types.ints.positive;
            default = 1;
            description = ''
              Jobs basalt runs at once. Must equal basalt's `max-running` for the model, or 1 when
              basalt was given none.
            '';
          };

          basaltUrl = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "http://127.0.0.1:8080";
            description = ''
              URL of an already-running basalt. Mutually exclusive with `basalt`; requires
              `basaltKeyFile`.
            '';
          };

          basaltKeyFile = mkOption {
            type = types.nullOr types.path;
            default = null;
            description = "File whose first line is the API key of the running basalt.";
          };

          basalt = mkOption {
            type = types.nullOr types.path;
            default = null;
            description = ''
              Basalt binary to start and supervise instead of attaching to a running server.
              Mutually exclusive with `basaltUrl`; arguments for `basalt serve` go in `basaltArgs`.
            '';
          };

          basaltArgs = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [
              "--config"
              "/var/lib/basalt/basalt_config.json"
            ];
            description = "Arguments passed to `basalt serve` after `--` when `basalt` is set.";
          };
        };
      };

      config = mkIf cfg.enable (mkMerge [
        {
          assertions = [
            {
              assertion = !cfg.worker.enable || cfg.worker.models != [ ];
              message = "prometheusComputed.worker.models must name at least one model when the worker is enabled.";
            }
            {
              assertion = !cfg.worker.enable || ((cfg.worker.basalt != null) != (cfg.worker.basaltUrl != null));
              message = "prometheusComputed.worker needs either basalt or basaltUrl, not both.";
            }
            {
              assertion = !cfg.worker.enable || cfg.worker.basaltUrl == null || cfg.worker.basaltKeyFile != null;
              message = "prometheusComputed.worker.basaltKeyFile is required with basaltUrl.";
            }
          ];
        }

        (mkIf cfg.orchestrator.enable {
          networking.firewall.allowedTCPPorts = optional cfg.orchestrator.openFirewall orchestratorPort;

          systemd.services.prometheus-computed-secrets = {
            description = "Generate the Prometheus compute certificate and secrets";
            wantedBy = [ "multi-user.target" ];
            before = [
              "prometheus-computed-orchestrator.service"
              "prometheus-computed-worker.service"
            ];

            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = cfg.user;
              Group = cfg.group;
              StateDirectory = "prometheus-computed";
              StateDirectoryMode = "0700";
              UMask = "0077";
              ExecStart = getExe secretsInit;

              NoNewPrivileges = true;
              PrivateTmp = true;
              ProtectHome = true;
              ProtectSystem = "strict";
            };
          };

          systemd.services.prometheus-computed-orchestrator = {
            description = "Prometheus compute orchestrator";
            wantedBy = [ "multi-user.target" ];
            after = [
              "network-online.target"
              "prometheus-computed-secrets.service"
            ];
            wants = [ "network-online.target" ];
            requires = [ "prometheus-computed-secrets.service" ];

            serviceConfig = {
              User = cfg.user;
              Group = cfg.group;
              StateDirectory = "prometheus-computed";
              StateDirectoryMode = "0700";
              ExecStart = lib.escapeShellArgs [
                (getExe cfg.package)
                "orchestrator"
                "--listen"
                cfg.orchestrator.listen
                "--http"
                cfg.orchestrator.http
                "--cert"
                certPath
                "--key"
                keyPath
                "--token-file"
                tokenPath
                "--api-key-file"
                apiKeyPath
              ];
              Restart = "on-failure";
              RestartSec = "5s";
              UMask = "0077";

              NoNewPrivileges = true;
              AmbientCapabilities = [ ];
              CapabilityBoundingSet = [ ];
              LockPersonality = true;
              MemoryDenyWriteExecute = true;
              PrivateDevices = true;
              PrivateTmp = true;
              ProtectClock = true;
              ProtectControlGroups = true;
              ProtectHome = true;
              ProtectHostname = true;
              ProtectKernelLogs = true;
              ProtectKernelModules = true;
              ProtectKernelTunables = true;
              ProtectSystem = "strict";
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_INET6"
                "AF_NETLINK"
                "AF_UNIX"
              ];
              RestrictNamespaces = true;
              RestrictRealtime = true;
              RestrictSUIDSGID = true;
              SystemCallArchitectures = "native";
              SystemCallFilter = [
                "@system-service"
                "~@privileged"
                "~@resources"
              ];
            };
          };
        })

        (mkIf cfg.worker.enable {
          systemd.services.prometheus-computed-worker =
            let
              workerArgs = [
                (getExe cfg.package)
                "worker"
                "--connect"
                cfg.worker.connect
                "--server-name"
                cfg.serverName
                "--trust"
                (toString cfg.worker.trustFile)
                "--worker-id"
                cfg.worker.id
                "--token-file"
                (toString cfg.worker.tokenFile)
                "--slots"
                (toString cfg.worker.slots)
              ]
              ++ lib.concatMap (model: [
                "--model"
                model
              ]) cfg.worker.models
              ++ (
                if cfg.worker.basaltUrl != null then
                  [
                    "--basalt-url"
                    cfg.worker.basaltUrl
                    "--basalt-key-file"
                    (toString cfg.worker.basaltKeyFile)
                  ]
                else
                  [
                    "--basalt"
                    (toString cfg.worker.basalt)
                    "--"
                  ]
                  ++ cfg.worker.basaltArgs
              );

              secrets = optional cfg.orchestrator.enable "prometheus-computed-secrets.service";
              basalt = optional (options ? basalt && config.basalt.service.enable) "basalt.service";
            in
            {
              description = "Prometheus compute worker";
              wantedBy = [ "multi-user.target" ];
              after = [
                "network-online.target"
              ]
              ++ secrets
              ++ basalt;
              wants = [
                "network-online.target"
              ]
              ++ basalt;
              requires = secrets;

              serviceConfig = {
                User = cfg.user;
                Group = cfg.group;
                StateDirectory = "prometheus-computed";
                StateDirectoryMode = "0700";
                ExecStart = lib.escapeShellArgs workerArgs;
                Restart = "on-failure";
                RestartSec = "5s";
                UMask = "0077";

                NoNewPrivileges = true;
                AmbientCapabilities = [ ];
                CapabilityBoundingSet = [ ];
                LockPersonality = true;
                MemoryDenyWriteExecute = true;
                PrivateDevices = true;
                PrivateTmp = true;
                ProtectClock = true;
                ProtectControlGroups = true;
                ProtectHome = cfg.worker.basalt == null;
                ProtectHostname = true;
                ProtectKernelLogs = true;
                ProtectKernelModules = true;
                ProtectKernelTunables = true;
                ProtectSystem = "strict";
                RestrictAddressFamilies = [
                  "AF_INET"
                  "AF_INET6"
                  "AF_NETLINK"
                  "AF_UNIX"
                ];
                RestrictNamespaces = true;
                RestrictRealtime = true;
                RestrictSUIDSGID = true;
                SystemCallArchitectures = "native";
                SystemCallFilter = [
                  "@system-service"
                  "~@privileged"
                  "~@resources"
                ];
              };
            };
        })

        # The root is a tmpfs on the preservation hosts: the certificate and secrets must survive
        # a reboot, and the worker's values must stay stable.
        (optionalAttrs (options ? persistence) {
          persistence.directories = [
            {
              directory = stateDir;
              inherit (cfg) user group;
            }
          ];
        })
      ]);
    };
}
