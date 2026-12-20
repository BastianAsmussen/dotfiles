{
  self,
  inputs,
  ...
}:
let
  # Evaluate NixOS modules without booting a VM.
  evalNixos =
    modules:
    (inputs.nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      specialArgs = {
        inherit self inputs;
        inherit (self) lib;

        outputs = self;
      };

      inherit modules;
    }).config;

  # Override nix-secrets-derived defaults so eval tests are hermetic.
  testUser = {
    preferences.user = {
      name = "testuser";
      fullName = "Test User";
      email = "test@example.com";
    };
  };
in
{
  perSystem =
    {
      pkgs,
      lib,
      system,
      ...
    }:
    let
      mkEvalTest =
        name: modules: assertFn:
        let
          cfg = evalNixos modules;
          ok = assertFn cfg;
        in
        assert lib.assertMsg ok "nixos-eval-${name}: assertion failed";
        pkgs.runCommandLocal "nixos-eval-${name}" { } "touch $out";

      # Self-signed CA and client certificate for the mTLS listener.
      mtlsCerts =
        pkgs.runCommand "mtls-certs"
          {
            nativeBuildInputs = [ pkgs.openssl ];
          }
          ''
            openssl req -x509 -newkey rsa:2048 -keyout ca.key -out ca.crt -days 3650 -nodes -subj "/CN=test-ca"
            openssl req -newkey rsa:2048 -keyout client.key -out client.csr -nodes -subj "/CN=test-client"
            openssl x509 -req -in client.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out client.crt -days 3650
            mkdir $out
            cp ca.crt ca.key client.crt client.key $out
          '';

      # Echoes every request header back as the response body.
      headerEcho =
        pkgs.writers.writePython3 "header-echo" { }
          # py
          ''
            import http.server


            class Handler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    body = "".join(
                        f"{field}: {value}\n" for field, value in self.headers.items()
                    ).encode()
                    self.send_response(200)
                    self.send_header("Content-Type", "text/plain")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)

                def log_message(self, format, *args):
                    pass


            http.server.ThreadingHTTPServer(("127.0.0.1", 8096), Handler).serve_forever()
          '';

      # Stands in for the gaming module so primaryBusy's hook options exist.
      gamemodeStub =
        { lib, ... }:
        {
          options.gamemode = {
            startHooks = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Commands to run when a gamemode session starts.";
            };

            endHooks = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Commands to run when a gamemode session ends.";
            };
          };
        };
    in
    {
      checks = {
        # `preferences.monitors` Option Tests.
        nixos-eval-monitors-default-empty = mkEvalTest "monitors-default-empty" [
          self.nixosModules.base
          testUser
        ] (cfg: cfg.preferences.monitors == { });

        nixos-eval-monitor-vrr-default-off = mkEvalTest "monitor-vrr-default-off" [
          self.nixosModules.base
          testUser
          {
            preferences.monitors.DP-1 = {
              width = 1920;
              height = 1080;
            };
          }
        ] (cfg: cfg.preferences.monitors.DP-1.vrr == "off");

        nixos-eval-monitor-scale-default-one = mkEvalTest "monitor-scale-default-one" [
          self.nixosModules.base
          testUser
          {
            preferences.monitors.DP-1 = {
              width = 1920;
              height = 1080;
            };
          }
        ] (cfg: cfg.preferences.monitors.DP-1.scale == 1.0);

        nixos-eval-monitor-enabled-default-true = mkEvalTest "monitor-enabled-default-true" [
          self.nixosModules.base
          testUser
          {
            preferences.monitors.DP-1 = {
              width = 1920;
              height = 1080;
            };
          }
        ] (cfg: cfg.preferences.monitors.DP-1.enabled);

        nixos-eval-monitor-disabled-flag = mkEvalTest "monitor-disabled-flag" [
          self.nixosModules.base
          testUser
          {
            preferences.monitors.DP-1 = {
              width = 1920;
              height = 1080;
              enabled = false;
            };
          }
        ] (cfg: !cfg.preferences.monitors.DP-1.enabled);

        # `preferences.user` Option Tests.
        nixos-eval-user-wheel-group = mkEvalTest "user-wheel-group" [ self.nixosModules.base testUser ] (
          cfg: builtins.elem "wheel" cfg.users.users.testuser.extraGroups
        );

        nixos-eval-user-is-normal = mkEvalTest "user-is-normal" [ self.nixosModules.base testUser ] (
          cfg: cfg.users.users.testuser.isNormalUser
        );

        nixos-eval-zsh-system-enabled = mkEvalTest "zsh-system-enabled" [
          self.nixosModules.base
          testUser
        ] (cfg: cfg.programs.zsh.enable);

        nixos-eval-fish-system-enabled = mkEvalTest "fish-system-enabled" [
          self.nixosModules.base
          testUser
        ] (cfg: cfg.programs.fish.enable);

        # SSH Module.
        nixos-eval-ssh-no-password-auth = mkEvalTest "ssh-no-password-auth" [
          self.nixosModules.base
          self.nixosModules.ssh
          testUser
        ] (cfg: !cfg.services.openssh.settings.PasswordAuthentication);

        nixos-eval-ssh-no-root-login = mkEvalTest "ssh-no-root-login" [
          self.nixosModules.base
          self.nixosModules.ssh
          testUser
        ] (cfg: cfg.services.openssh.settings.PermitRootLogin == "no");

        nixos-eval-ssh-pubkey-only = mkEvalTest "ssh-pubkey-only" [
          self.nixosModules.base
          self.nixosModules.ssh
          testUser
        ] (cfg: cfg.services.openssh.settings.AuthenticationMethods == "publickey");

        # Jellyfin Module.
        nixos-eval-jellyfin-security =
          mkEvalTest "jellyfin-security"
            [
              self.nixosModules.base
              self.nixosModules.jellyfin
              testUser
              { jellyfin.enable = true; }
            ]
            (
              cfg:
              builtins.length cfg.services.jellyfin.package.patches == 4
              && lib.any (
                p: lib.hasInfix "unauthenticated-stream-endpoints" (toString p)
              ) cfg.services.jellyfin.package.patches
              && cfg.systemd.services.jellyfin.serviceConfig.MemoryMax == "4G"
              && lib.hasInfix "169.254.0.0/16" cfg.networking.nftables.tables."jellyfin-egress".content
            );

        # Bluetooth Module.
        nixos-eval-bluetooth-enabled = mkEvalTest "bluetooth-enabled" [
          self.nixosModules.base
          self.nixosModules.bluetooth
          testUser
        ] (cfg: cfg.hardware.bluetooth.enable);

        nixos-eval-bluetooth-power-on-boot = mkEvalTest "bluetooth-power-on-boot" [
          self.nixosModules.base
          self.nixosModules.bluetooth
          testUser
        ] (cfg: cfg.hardware.bluetooth.powerOnBoot);

        # Prometheus-chan's Discord bot: outbound only, secrets as credentials, and the walls up.
        nixos-eval-prometheus-discord =
          mkEvalTest "prometheus-discord"
            [
              self.nixosModules.base
              self.nixosModules.preservation
              self.nixosModules.prometheusDiscord
              inputs.sops-nix.nixosModules.sops
              testUser
              {
                prometheusDiscord = {
                  enable = true;
                  guildId = 1;
                  channelId = 2;
                  masterIds = [ 3 ];
                  companion = {
                    checkIn = "0 12 * * *";
                    idleAfter = "2h";
                    activeHours = "09:00-23:00";
                    dailyRice = 7;
                    perWakeRice = 2;
                    fireLimit = 4;
                  };

                  management = {
                    mode = "apply";
                    managedCategoryIds = [ 1580881461924593704 ];
                    allowCategoryCreate = true;
                    allowedNamePrefixes = [ "pc-" ];
                    protectedChannelIds = [ 1580874523912441877 ];
                    roles = true;
                    guildSettings = false;
                  };

                  gateway = {
                    membersIntent = true;
                    presenceIntent = true;
                  };

                  journal = {
                    enable = true;
                    model = "cheapinf/deepseek-v4.1-flash-1214";
                    skipChannels = [ 1580874523912441877 ];
                  };

                  feelings = {
                    notes = true;
                    reflect = true;
                    reflectModel = "cheapinf/qwen3.7-flash";
                  };
                };
              }
            ]
            (
              cfg:
              let
                unit = cfg.systemd.services.prometheus-discord.serviceConfig;
                has = needle: builtins.any (item: lib.hasInfix needle item);
              in
              cfg.services.prometheus-discord.companion.checkIn == "0 12 * * *"
              && cfg.services.prometheus-discord.companion.idleAfter == "2h"
              && cfg.services.prometheus-discord.companion.activeHours == "09:00-23:00"
              && cfg.services.prometheus-discord.companion.dailyRice == 7
              && cfg.services.prometheus-discord.companion.perWakeRice == 2
              && cfg.services.prometheus-discord.companion.fireLimit == 4
              && cfg.services.prometheus-discord.settings.management.mode == "apply"
              &&
                cfg.services.prometheus-discord.settings.management.managed_category_ids == [ 1580881461924593704 ]
              && cfg.services.prometheus-discord.settings.management.allow_category_create
              && cfg.services.prometheus-discord.settings.management.allowed_name_prefixes == [ "pc-" ]
              &&
                cfg.services.prometheus-discord.settings.management.protected_channel_ids == [ 1580874523912441877 ]
              && cfg.services.prometheus-discord.settings.management.roles
              && !cfg.services.prometheus-discord.settings.management.guild_settings
              && cfg.services.prometheus-discord.settings.gateway.members_intent
              && cfg.services.prometheus-discord.settings.gateway.presence_intent
              && cfg.services.prometheus-discord.settings.journal.model == "cheapinf/deepseek-v4.1-flash-1214"
              && cfg.services.prometheus-discord.settings.journal.skip_channels == [ 1580874523912441877 ]
              && cfg.services.prometheus-discord.settings.feelings.notes
              && cfg.services.prometheus-discord.settings.feelings.reflect
              && cfg.services.prometheus-discord.settings.feelings.reflect_model == "cheapinf/qwen3.7-flash"
              && unit.DynamicUser
              && unit.ProtectSystem == "strict"
              && has "10.0.0.0/8" unit.IPAddressDeny
              && has "169.254.0.0/16" unit.IPAddressDeny
              && unit.IPAddressAllow == [ "127.0.0.53" ]
              && has "discord-token:/run/secrets/prometheus-discord/token" unit.LoadCredential
              && has "llm-key:/run/secrets/prometheus-discord/llm-key" unit.LoadCredential
              && cfg.networking.firewall.allowedTCPPorts == [ ]
              && builtins.elem "/var/lib/private/prometheus-discord" cfg.persistence.directories
              && cfg.sops.secrets."prometheus-discord/token".restartUnits == [ "prometheus-discord.service" ]
            );

        # Prometheus compute: the cert generation keeps CA:FALSE, the services use the generated
        # files, the worker attaches to basalt with its key, and state survives the tmpfs root.
        nixos-eval-prometheus-computed =
          mkEvalTest "prometheus-computed"
            [
              self.nixosModules.base
              self.nixosModules.preservation
              self.nixosModules.prometheusComputed
              inputs.sops-nix.nixosModules.sops
              testUser
              {
                networking.hostName = "gpu-test";

                prometheusComputed = {
                  enable = true;
                  orchestrator.openFirewall = true;
                  worker = {
                    enable = true;
                    models = [ "qwen4" ];
                    slots = 1;
                    basaltUrl = "http://127.0.0.1:8080";
                    basaltKeyFile = "/var/lib/basalt/api-key";
                  };
                };
              }
            ]
            (
              cfg:
              let
                orchestrator = cfg.systemd.services.prometheus-computed-orchestrator.serviceConfig;
                worker = cfg.systemd.services.prometheus-computed-worker.serviceConfig;
                secrets = cfg.systemd.services.prometheus-computed-secrets.serviceConfig;
                has = needle: text: lib.hasInfix needle text;
                persisted = lib.any (
                  entry:
                  (if builtins.isString entry then entry else entry.directory) == "/var/lib/prometheus-computed"
                ) cfg.persistence.directories;
              in
              has "orchestrator" orchestrator.ExecStart
              && has "--listen 0.0.0.0:7700" orchestrator.ExecStart
              && has "--http 127.0.0.1:7701" orchestrator.ExecStart
              && has "--cert /var/lib/prometheus-computed/cert.pem" orchestrator.ExecStart
              && has "--key /var/lib/prometheus-computed/key.pem" orchestrator.ExecStart
              && has "--token-file /var/lib/prometheus-computed/token" orchestrator.ExecStart
              && has "--api-key-file /var/lib/prometheus-computed/apikey" orchestrator.ExecStart
              && has "worker" worker.ExecStart
              && has "--worker-id gpu-test" worker.ExecStart
              && has "--server-name orchestrator.example" worker.ExecStart
              && has "--trust /var/lib/prometheus-computed/cert.pem" worker.ExecStart
              && has "--token-file /var/lib/prometheus-computed/token" worker.ExecStart
              && has "--model qwen4" worker.ExecStart
              && has "--slots 1" worker.ExecStart
              && has "--basalt-url http://127.0.0.1:8080" worker.ExecStart
              && has "--basalt-key-file /var/lib/basalt/api-key" worker.ExecStart
              && secrets.User == "testuser"
              && builtins.elem 7700 cfg.networking.firewall.allowedTCPPorts
              && persisted
            );

        # Agent Box Module.
        nixos-eval-agent-box-isolation =
          mkEvalTest "agent-box-isolation"
            [
              self.nixosModules.base
              self.nixosModules.agentBox
              inputs.sops-nix.nixosModules.sops
              testUser
              { agentBox.enable = true; }
            ]
            (
              cfg:
              let
                box = cfg.containers.agents;
                rules = cfg.networking.nftables.tables.agent-box.content;
              in
              box.privateUsers == "pick"
              && box.privateNetwork
              && box.bindMounts == { }
              && builtins.elem "--bind=/srv/agents:/home/agent/workspace:idmap" box.extraFlags
              && builtins.elem "--load-credential=LLM_API_KEY:/run/secrets/agents/llm-api-key" box.extraFlags
              && lib.hasInfix ''iifname "ve-agents" drop'' rules
              && lib.hasInfix "192.168.0.0/16" rules
              && lib.hasInfix "10.0.0.0/8" rules
              && builtins.elem "nosuid" cfg.fileSystems."/srv/agents".options
            );

        nixos-eval-agent-box-companion =
          mkEvalTest "agent-box-companion"
            [
              self.nixosModules.base
              self.nixosModules.agentBox
              inputs.sops-nix.nixosModules.sops
              testUser
              {
                agentBox = {
                  enable = true;
                  companion.enable = true;
                };
              }
            ]
            (
              cfg:
              let
                box = cfg.containers.agents;
                bridge = cfg.systemd.user.services.agent-bridge;
              in
              # The bridge sits in the shared workspace; the inbox is a separate read-only mount, so
              # nothing in the box can forge what the operator said or showed.
              builtins.elem "--bind-ro=/srv/agents-bridge/in:/home/agent/bridge-in:idmap" box.extraFlags
              && builtins.elem "--bind=/srv/agents:/home/agent/workspace:idmap" box.extraFlags
              && !(lib.any (flag: lib.hasPrefix "--bind=/srv/agents-bridge" flag) box.extraFlags)
              && builtins.elem "d /srv/agents/.bridge 0750 testuser testuser -" cfg.systemd.tmpfiles.rules
              && builtins.elem "d /srv/agents-bridge/in/screen 0750 testuser testuser -" cfg.systemd.tmpfiles.rules
              # No voice is set, so the helper may only notify, and it may not use the network.
              && lib.hasInfix "--allow notify --per-hour 12" bridge.serviceConfig.ExecStart
              && !(lib.hasInfix "--speak-cmd" bridge.serviceConfig.ExecStart)
              && bridge.serviceConfig.RestrictAddressFamilies == [ "AF_UNIX" ]
              && bridge.serviceConfig.NoNewPrivileges
              && builtins.any (p: lib.getName p == "agent-screen") cfg.environment.systemPackages
              && !(builtins.any (p: lib.getName p == "agent-listen") cfg.environment.systemPackages)
            );

        nixos-eval-agent-box-guest-contract =
          mkEvalTest "agent-box-guest-contract"
            [
              self.nixosModules.agentBoxGuest
              {
                agentBoxGuest = {
                  credentials = [ "LLM_API_KEY" ];

                  harness = {
                    enable = true;
                    command = "/bin/true";
                  };
                };
              }
            ]
            (
              cfg:
              let
                contract = cfg.agentBoxGuest.contract;
                unit = cfg.systemd.services.agent-harness;
                env = unit.environment;
              in
              contract.AGENT_WORKSPACE == "/home/agent/workspace"
              && contract.AGENT_STATE_DIR == "/var/lib/agent-box/state"
              && contract.AGENT_CREDENTIALS_DIR == "/run/agent-credentials"
              && contract.AGENT_TOKEN_FILE == "/var/lib/agent-box/agent-token"
              && contract.AGENT_LLM_API_KEY_FILE == "/run/agent-credentials/LLM_API_KEY"
              && contract.SEARXNG_URL == "http://127.0.0.1:8888"
              && unit.serviceConfig.User == "agent"
              && unit.serviceConfig.WorkingDirectory == "/home/agent/workspace"
              && unit.serviceConfig.ExecStart == "/bin/true"
              && env.AGENT_LLM_MODEL == "deepseek-v4.1-flash-1214"
              && env.AGENT_LLM_API_KEY_FILE == "/run/agent-credentials/LLM_API_KEY"
              && cfg.services.searx.enable
            );

        nixos-eval-agent-box-prometheus =
          mkEvalTest "agent-box-prometheus"
            [
              self.nixosModules.agentBoxGuest
              { agentBoxGuest.credentials = [ "LLM_API_KEY" ]; }
            ]
            (
              cfg:
              let
                harness = cfg.agentBoxGuest.harness;
                unit = cfg.systemd.services.agent-harness;
              in
              harness.enable
              && builtins.elem harness.package cfg.environment.systemPackages
              && lib.hasInfix "/bin/prometheus serve --socket /var/lib/agent-box/state/prometheus/serve.sock --max-tokens 32768" unit.serviceConfig.ExecStart
              && lib.hasSuffix "prometheus-config.toml" unit.environment.PROMETHEUS_CONFIG
              && unit.environment.XDG_STATE_HOME == "/var/lib/agent-box/state"
              && unit.environment.SEARXNG_BASE_URL == "http://127.0.0.1:8888"
              && !(unit.environment ? LLM_API_KEY)
            );

        nixos-eval-agent-box-guest-companion =
          mkEvalTest "agent-box-guest-companion"
            [
              self.nixosModules.agentBoxGuest
              {
                agentBoxGuest = {
                  credentials = [ "LLM_API_KEY" ];
                  companion = {
                    enable = true;
                    activeHours = "09:00-23:00";
                    visionModel = "vl";
                  };
                };
              }
            ]
            (
              cfg:
              let
                unit = cfg.systemd.services.agent-harness;
                config = builtins.readFile unit.environment.PROMETHEUS_CONFIG;
              in
              # She is on by the file, so the harness, its schedule and `agent-attach` agree.
              lib.hasInfix "[companion]" config
              && lib.hasInfix "enabled = true" config
              && lib.hasInfix ''bridge = "/home/agent/workspace/.bridge"'' config
              # Input comes from the read-only mount, never from the workspace.
              && lib.hasInfix ''bridge_in = "/home/agent/bridge-in"'' config
              && lib.hasInfix ''active_hours = "09:00-23:00"'' config
              && lib.hasInfix ''effort = "high"'' config
              && lib.hasInfix ''model = "agent/vl"'' config
              && lib.hasInfix "daily_rice = 20" config
              # Nothing she may not do is switched on by default.
              && lib.hasInfix "write = false" config
              && lib.hasInfix "voice = false" config
            );

        nixos-eval-agent-box-guest-disabled =
          mkEvalTest "agent-box-guest-disabled"
            [
              self.nixosModules.agentBoxGuest
              {
                agentBoxGuest = {
                  llm.enable = false;
                  searx.enable = false;
                };
              }
            ]
            (
              cfg:
              let
                contract = cfg.agentBoxGuest.contract;
              in
              !(contract ? AGENT_LLM_API_KEY_FILE)
              && !(contract ? SEARXNG_URL)
              && !cfg.services.searx.enable
              && !(cfg.systemd.services ? agent-harness)
            );
      }
      // lib.optionalAttrs (system == "x86_64-linux") {
        # VM tests: runtime behaviour (x86_64 only)
        nixos-vm-jellyfin-patched = pkgs.testers.nixosTest {
          name = "jellyfin-patched";
          nodes.machine =
            { lib, ... }:
            {
              imports = [
                self.nixosModules.base
                self.nixosModules.jellyfin
              ];

              preferences.user = {
                name = lib.mkForce "alice";
                fullName = lib.mkForce "Alice Test";
                email = lib.mkForce "alice@test.com";
                authorizedKeyFiles = [ ];
              };

              jellyfin.enable = true;
              services = {
                meilisearch.enable = lib.mkForce false;
                shoko.enable = lib.mkForce false;
              };

              virtualisation = {
                graphics = false;
                # Jellyfin requires at least 2 GiB of free space in its data directory.
                diskSize = 3 * 1024;
              };
            };

          testScript = ''
            machine.wait_for_unit("jellyfin.service")
            machine.wait_for_open_port(8096)
            machine.wait_until_succeeds("journalctl --since -1m --unit jellyfin --grep 'Startup complete'")
            machine.succeed("curl --fail --silent --max-time 10 http://localhost:8096/System/Info/Public | grep -q 'Jellyfin Server'")

            # Item IDs are predictable, so progressive stream endpoints must
            # reject anonymous requests even for well-formed IDs.
            machine.succeed("test \"$(curl -s -o /dev/null -w '%{http_code}' 'http://localhost:8096/Videos/4774f6f7e4ceff509cc82a6c50bb1b98/stream?static=true')\" = 401")
            machine.succeed("test \"$(curl -s -o /dev/null -w '%{http_code}' 'http://localhost:8096/Audio/4774f6f7e4ceff509cc82a6c50bb1b98/stream?static=true')\" = 401")
            machine.succeed("test \"$(curl -s -o /dev/null -w '%{http_code}' 'http://localhost:8096/Videos/4774f6f7e4ceff509cc82a6c50bb1b98/4774f6f7e4ceff509cc82a6c50bb1b98/Subtitles/0/Stream.vtt')\" = 401")
          '';
        };

        nixos-vm-user-created = pkgs.testers.nixosTest {
          name = "user-created";
          nodes.machine =
            { lib, ... }:
            {
              imports = [ self.nixosModules.base ];
              preferences.user = {
                name = lib.mkForce "alice";
                fullName = lib.mkForce "Alice Test";
                email = lib.mkForce "alice@test.com";
              };

              preferences.user.authorizedKeyFiles = [ ];
              virtualisation.graphics = false;
            };

          testScript = ''
            machine.wait_for_unit("multi-user.target")
            machine.succeed("id alice")
            machine.succeed("id alice | grep -q wheel")
            machine.succeed("getent passwd alice | grep -q fish")
          '';
        };

        nixos-vm-ssh-running = pkgs.testers.nixosTest {
          name = "ssh-running";
          nodes.machine =
            { lib, ... }:
            {
              imports = [
                self.nixosModules.base
                self.nixosModules.ssh
              ];
              preferences.user = {
                name = lib.mkForce "alice";
                fullName = lib.mkForce "Alice Test";
                email = lib.mkForce "alice@test.com";
              };

              preferences.user.authorizedKeyFiles = [ ];
              virtualisation.graphics = false;
            };

          testScript = ''
            machine.wait_for_unit("sshd.service")
            machine.succeed("ss -tlnp | grep -q :22")
          '';
        };

        nixos-vm-caddy-edge = pkgs.testers.nixosTest {
          name = "caddy-edge";
          nodes = {
            edge =
              { pkgs, ... }:
              {
                imports = [
                  self.nixosModules.caddy
                  self.nixosModules.primaryMirror
                ];

                virtualisation = {
                  graphics = false;
                  vlans = [ 1 ];
                };

                networking.interfaces.eth1.ipv4.addresses = [
                  {
                    address = "10.10.0.1";
                    prefixLength = 24;
                  }
                ];

                # Use unreachable ACME with self-signed certificates.
                security.acme = {
                  acceptTerms = true;
                  defaults = {
                    email = "test@example.com";
                    dnsProvider = "cloudflare";
                    environmentFile = pkgs.writeText "acme-env" "CF_DNS_API_TOKEN=stub";
                    server = "https://acme.invalid/dir";
                  };
                };

                caddy = {
                  extended = true;
                  openFirewall = true;
                  listenAddresses = [ "127.0.0.1" ];
                  defaultPort = 8443;
                };

                primaryMirror = {
                  enable = true;

                  # Keeps failover inside the test's bounded waits.
                  healthInterval = "2s";
                  mtlsNames = [ "shoko.asmussen.tech" ];
                  passthroughNames = [
                    "jellyfin.asmussen.tech"
                    "asmussen.tech"
                  ];
                };

                services.caddy.virtualHosts = {
                  # Binds :443, the layer4 listener's fallthrough site.
                  "covenantofearth.org:443" = {
                    listenAddresses = [ ];
                    extraConfig = ''respond "covenant-edge" 200'';
                  };

                  "jellyfin.asmussen.tech".extraConfig = "respond 503";
                  "asmussen.tech".extraConfig = ''respond "asmussen-edge" 200'';
                };
              };

            primary =
              { pkgs, ... }:
              {
                imports = [
                  self.nixosModules.base
                  self.nixosModules.caddy
                  self.nixosModules.primaryBusy
                  gamemodeStub
                  testUser
                ];

                virtualisation = {
                  graphics = false;
                  vlans = [ 1 ];
                };

                networking = {
                  nftables.enable = true;

                  interfaces.eth1.ipv4.addresses = [
                    {
                      address = "10.10.0.2";
                      prefixLength = 24;
                    }
                  ];

                  hosts."127.0.0.1" = [ "shoko.asmussen.tech" ];

                  # The module's rules match wg0, which this VM does not have.
                  firewall.extraInputRules = ''
                    iifname "eth1" ip saddr 10.10.0.1 tcp dport 443 accept
                    iifname "eth1" ip saddr { 10.10.0.1, 10.10.0.3 } tcp dport 8443 accept
                    iifname "eth1" ip saddr 10.10.0.1 tcp dport 9444 accept
                  '';
                };

                # Use unreachable ACME with self-signed certificates.
                security.acme = {
                  acceptTerms = true;
                  defaults = {
                    email = "test@example.com";
                    dnsProvider = "cloudflare";
                    environmentFile = pkgs.writeText "acme-env" "CF_DNS_API_TOKEN=stub";
                    server = "https://acme.invalid/dir";
                  };
                };

                preferences.user.authorizedKeyFiles = [ ];

                caddy = {
                  extended = true;
                  listenAddresses = [ "10.10.0.2" ];
                  servers."10.10.0.2:443" = ''
                    listener_wrappers {
                      proxy_protocol {
                        allow 10.10.0.1/32
                      }

                      tls
                    }
                  '';
                };

                primaryBusy.enable = true;

                services.caddy.virtualHosts = {
                  "jellyfin.asmussen.tech" = {
                    extraConfig = "reverse_proxy localhost:8096";
                  };

                  "asmussen.tech" = {
                    extraConfig = "reverse_proxy localhost:8096";
                  };

                  # Only port 8443 requires a client certificate.
                  "shoko.asmussen.tech:8443" = {
                    clientCA = "${mtlsCerts}/ca.crt";
                    extraConfig = "reverse_proxy localhost:8096";
                  };

                  "shoko.asmussen.tech" = {
                    listenAddresses = [
                      "127.0.0.1"
                      "::1"
                    ];
                    extraConfig = "reverse_proxy localhost:8096";
                  };
                };

                systemd.services.header-echo = {
                  description = "Echoes request headers for the proxy assertions";
                  wantedBy = [ "multi-user.target" ];
                  serviceConfig.ExecStart = headerEcho;
                };

                environment.systemPackages = [ pkgs.curl ];
              };

            client =
              { pkgs, ... }:
              {
                virtualisation = {
                  graphics = false;
                  vlans = [ 1 ];
                };

                networking = {
                  interfaces.eth1.ipv4.addresses = [
                    {
                      address = "10.10.0.3";
                      prefixLength = 24;
                    }
                  ];

                  hosts = {
                    "10.10.0.1" = [
                      "jellyfin.asmussen.tech"
                      "asmussen.tech"
                      "covenantofearth.org"
                    ];

                    "10.10.0.2" = [ "shoko.asmussen.tech" ];
                  };
                };

                environment = {
                  systemPackages = [ pkgs.curl ];

                  # The certificate must exist inside the VM image.
                  etc = {
                    "mtls-client.crt".source = "${mtlsCerts}/client.crt";
                    "mtls-client.key".source = "${mtlsCerts}/client.key";
                  };
                };
              };
          };

          testScript = ''
            import datetime as dt

            start_all()

            edge.wait_for_unit("caddy.service")
            primary.wait_for_unit("caddy.service")
            primary.wait_for_unit("primary-available.socket")
            primary.wait_for_unit("header-echo.service")

            # Passthrough preserves the client address.
            client.succeed(
                "curl -k https://jellyfin.asmussen.tech/"
                " | grep -q 'X-Forwarded-For: 10.10.0.3'"
            )

            # Covenant terminates on the edge.
            client.succeed(
                "curl -k https://covenantofearth.org/ | grep -q covenant-edge"
            )

            # The client-certificate listener refuses bare clients, directly and via the edge.
            client.fail(
                "curl -k --max-time 10 https://shoko.asmussen.tech:8443/"
            )
            client.succeed(
                "curl -k --max-time 10 --cert /etc/mtls-client.crt --key /etc/mtls-client.key"
                " -o /dev/null -w '%{http_code}' https://shoko.asmussen.tech:8443/"
                " | grep -q 200"
            )
            client.fail(
                "curl -k --max-time 10 --resolve shoko.asmussen.tech:443:10.10.0.1"
                " https://shoko.asmussen.tech/"
            )
            client.succeed(
                "curl -k --max-time 10 --cert /etc/mtls-client.crt --key /etc/mtls-client.key"
                " --resolve shoko.asmussen.tech:443:10.10.0.1"
                " -o /dev/null -w '%{http_code}' https://shoko.asmussen.tech/ | grep -q 200"
            )

            # Loopback on the primary bypasses the client-certificate requirement.
            primary.succeed(
                "curl -k https://shoko.asmussen.tech/ | grep -q 'X-Forwarded-For: 127.0.0.1'"
            )

            # The mirror fails over to its own sites while the primary is unavailable.
            primary.succeed("systemctl stop primary-busy-sync.timer")
            primary.succeed("systemctl stop primary-available.socket")
            client.wait_until_succeeds(
                "curl -k -o /dev/null -w '%{http_code}' https://jellyfin.asmussen.tech/"
                " | grep -q 503",
                timeout=dt.timedelta(seconds=15),
            )
            client.wait_until_succeeds(
                "curl -k https://asmussen.tech/ | grep -q asmussen-edge",
                timeout=dt.timedelta(seconds=15),
            )

            # The primary takes over once its availability port answers again.
            primary.succeed("systemctl start primary-available.socket")
            client.wait_until_succeeds(
                "curl -k https://jellyfin.asmussen.tech/"
                " | grep -q 'X-Forwarded-For: 10.10.0.3'",
                timeout=dt.timedelta(seconds=15),
            )
            primary.succeed("systemctl start primary-busy-sync.timer")

            # Only the mirror may reach the PROXY listener.
            client.fail(
                "curl -k --connect-timeout 3 --resolve jellyfin.asmussen.tech:443:10.10.0.2"
                " https://jellyfin.asmussen.tech/"
            )
          '';
        };

        nixos-vm-agent-box-isolation = pkgs.testers.nixosTest {
          name = "agent-box-isolation";
          nodes.machine =
            { pkgs, ... }:
            {
              imports = [
                self.nixosModules.base
                self.nixosModules.agentBox
                inputs.sops-nix.nixosModules.sops
                testUser
              ];

              preferences.user.authorizedKeyFiles = [ ];
              virtualisation = {
                graphics = false;
                memorySize = 2048;

                # Idmapped binds of the store need a filesystem that supports them, not 9p.
                useNixStoreImage = true;
                writableStore = false;

                # The VM replaces `fileSystems`; the eval test covers the module's own entry.
                fileSystems."/srv/agents" = {
                  device = "/srv/agents";
                  fsType = "none";
                  options = [
                    "bind"
                    "nosuid"
                    "nodev"
                    "x-mount.mkdir"
                  ];
                };
              };

              # nspawn binds the Nix database, which a read-only store image lacks.
              systemd.tmpfiles.rules = [ "d /nix/var/nix/db 0755 root root -" ];

              # Stands in for the desktop's notification daemon, and records what it was asked to show.
              environment.systemPackages = [
                inputs.prometheus.packages.${pkgs.stdenv.hostPlatform.system}.prometheus-bridge
                (pkgs.writeShellScriptBin "notify-send" ''
                  printf '%s\n' "$*" >> /tmp/notified
                '')
              ];

              agentBox = {
                enable = true;
                credentials = { };
                companion.enable = true;

                guest.agentBoxGuest = {
                  # The model endpoint is covered by the eval tests; no secrets are passed here.
                  llm.enable = false;

                  harness = {
                    enable = true;
                    command = "${pkgs.writeShellScript "fake-harness" ''
                      ${pkgs.coreutils}/bin/env | ${pkgs.gnugrep}/bin/grep -E '^(AGENT_|SEARXNG_)' | ${pkgs.coreutils}/bin/sort > /home/agent/workspace/harness-env
                      exec ${pkgs.coreutils}/bin/sleep infinity
                    ''}";
                  };
                };
              };

              # A host service, open on every interface, that the box must not reach.
              networking.firewall.allowedTCPPorts = [ 8000 ];
              systemd.services.host-http = {
                wantedBy = [ "multi-user.target" ];
                script = "${pkgs.python3}/bin/python -m http.server 8000 --bind 0.0.0.0";
              };
            };

          testScript = ''
            def box(cmd):
                return f"nixos-container run agents -- {cmd}"

            machine.wait_for_unit("container@agents.service")
            machine.wait_for_unit("host-http.service")
            machine.wait_for_open_port(8000)

            # The container runs under a shifted UID range, not as host root.
            leader = machine.succeed("machinectl show agents -p Leader --value").strip()
            uid = int(machine.succeed(f"ps -o uid= -p {leader}").strip())
            assert uid > 65535, f"container root is host UID {uid}"

            # The host can reach the container, the container cannot reach the host.
            machine.succeed("ping -c1 -W2 10.233.1.2")
            machine.wait_until_succeeds(box("systemctl is-active searx.service"))
            machine.fail(box("ping -c1 -W2 10.233.1.1"))
            machine.fail(box("curl -sf --connect-timeout 3 http://10.233.1.1:8000"))
            machine.fail(box("curl -sf --connect-timeout 3 http://192.168.1.1:8000"))

            # SearXNG answers the JSON API on loopback.
            machine.wait_until_succeeds(
                box("curl -sf 'http://127.0.0.1:8888/search?q=nixos&format=json'")
            )

            # The agent's workspace files belong to the host user.
            machine.succeed(box("runuser -u agent -- touch /home/agent/workspace/probe"))
            machine.succeed("test \"$(stat -c %U /srv/agents/probe)\" = testuser")
            machine.succeed("findmnt -no OPTIONS /srv/agents | grep -q nosuid")
            machine.succeed("findmnt -no OPTIONS /srv/agents | grep -q nodev")

            # The harness runs as the agent with the contract in its environment.
            machine.wait_until_succeeds(box("systemctl is-active agent-harness.service"))
            machine.wait_until_succeeds(
                "grep -q '^AGENT_WORKSPACE=/home/agent/workspace$' /srv/agents/harness-env"
            )
            machine.succeed(
                "grep -q '^AGENT_CREDENTIALS_DIR=/run/agent-credentials$' /srv/agents/harness-env"
            )
            machine.succeed(
                "grep -q '^AGENT_TOKEN_FILE=/var/lib/agent-box/agent-token$' /srv/agents/harness-env"
            )
            machine.succeed("test \"$(stat -c %U /srv/agents/harness-env)\" = testuser")
            machine.fail("grep -q '^AGENT_LLM_' /srv/agents/harness-env")

            # The companion's bridge. The box can read what the host heard and saw, and cannot
            # write it, so nothing inside can forge the operator's voice.
            machine.succeed("echo '{\"v\":1,\"id\":\"u1\",\"ts\":1,\"type\":\"utterance\",\"text\":\"hi\"}' > /srv/agents-bridge/in/voice/1.json")
            machine.succeed(box("cat /home/agent/bridge-in/voice/1.json"))
            machine.fail(box("runuser -u agent -- touch /home/agent/bridge-in/voice/forged.json"))
            machine.fail(box("runuser -u agent -- touch /home/agent/bridge-in/screen/forged.json"))

            # What the box writes to the bridge reaches the desktop through the helper, once.
            machine.succeed(
                box(
                    "runuser -u agent -- sh -c \""
                    "mkdir -p /home/agent/workspace/.bridge/out && "
                    "echo '{\\\"v\\\":1,\\\"id\\\":\\\"t1\\\",\\\"ts\\\":1,\\\"type\\\":\\\"notify\\\",\\\"title\\\":\\\"Rice\\\",\\\"body\\\":\\\"I am hungry\\\",\\\"urgency\\\":\\\"normal\\\"}' "
                    "> /home/agent/workspace/.bridge/out/1-t1.json\""
                )
            )
            machine.succeed("echo garbage > /srv/agents/.bridge/out/2-bad.json")
            machine.succeed("prometheus-bridge --bridge /srv/agents/.bridge --allow notify --once")
            machine.succeed("grep -q 'Rice I am hungry' /tmp/notified")
            machine.fail("test -e /srv/agents/.bridge/out/1-t1.json")
            machine.succeed("test -e /srv/agents/.bridge/rejected/2-bad.json")
            machine.succeed("grep -rq delivered /srv/agents/.bridge/ack")
            machine.succeed("grep -rq rejected /srv/agents/.bridge/ack")
            machine.succeed("test \"$(wc -l < /tmp/notified)\" = 1")

            # The host's stop file is visible inside, without entering the box.
            machine.succeed("touch /srv/agents/.bridge/KILL")
            machine.succeed(box("test -e /home/agent/workspace/.bridge/KILL"))
          '';
        };
      };
    };
}
