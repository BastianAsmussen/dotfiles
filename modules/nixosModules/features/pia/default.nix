{
  flake.nixosModules.pia =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        getExe
        listToAttrs
        mkEnableOption
        mkIf
        mkOption
        types
        ;

      cfg = config.pia;

      baseHardening = {
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateIPC = true;
        ProtectKernelTunables = true;
        ProtectKernelLogs = true;
        ProtectClock = true;
        LockPersonality = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        RemoveIPC = true;
      };

      piaCaCert = lib.custom.keys.selectCertPath "pia-ca.rsa.4096.crt" lib.custom.keys.default;

      withQbt = builtins.elem "qbittorrent" cfg.boundServices;
      qbtUser = config.services.qbittorrent.user;

      runtimeEnv = {
        INTERFACE = cfg.interface;
        REGION = cfg.region;
        TABLE = toString cfg.routeTable;
        CA_CERT = toString piaCaCert;
        STATE_DIR = "/run/pia";
        QBT_USER = lib.optionalString withQbt qbtUser;
      };

      connectScript = pkgs.writeShellApplication {
        name = "pia-connect";

        runtimeInputs = with pkgs; [
          coreutils
          curl
          iproute2
          jq
          wireguard-tools
        ];

        runtimeEnv = runtimeEnv // {
          PIA_USERNAME_FILE = config.sops.secrets."services/pia/username".path;
          PIA_PASSWORD_FILE = config.sops.secrets."services/pia/password".path;
        };

        text = builtins.readFile ./scripts/connect.sh;
      };

      disconnectScript = pkgs.writeShellApplication {
        inherit runtimeEnv;

        name = "pia-disconnect";
        runtimeInputs = with pkgs; [
          coreutils
          iproute2
        ];

        text = builtins.readFile ./scripts/disconnect.sh;
      };

      portForwardScript = pkgs.writeShellApplication {
        inherit runtimeEnv;

        name = "pia-port-forward";
        runtimeInputs = with pkgs; [
          coreutils
          curl
          jq
        ];

        text = builtins.readFile ./scripts/port-forward.sh;
      };

      syncPortScript = pkgs.writeShellApplication {
        name = "pia-sync-port";

        # runtimeEnv generates unquoted shell-safe usernames such as admin.
        excludeShellChecks = [ "SC2209" ];

        runtimeInputs = with pkgs; [
          coreutils
          curl
        ];

        runtimeEnv = {
          BASE_URL = "http://${cfg.portSync.address}:${toString cfg.portSync.port}";
          QBT_PASSWORD_FILE = cfg.portSync.passwordFile;
          QBT_USERNAME = cfg.portSync.username;
          STATE_DIR = "/run/pia";
        };

        text = builtins.readFile ./scripts/sync-port.sh;
      };
    in
    {
      options.pia = {
        enable = mkEnableOption "PIA WireGuard VPN";

        region = mkOption {
          type = types.str;
          default = "nl_amsterdam";
          description = "PIA region ID (e.g. \"nl_amsterdam\", \"us_east\").";
        };

        interface = mkOption {
          type = types.str;
          default = "pia0";
          description = "WireGuard interface name for the PIA tunnel.";
        };

        routeTable = mkOption {
          type = types.int;
          default = 100;
          description = "Policy routing table used to route bound-service traffic through the VPN.";
        };

        boundServices = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "systemd service names (without .service suffix) that must not run without the PIA tunnel.";
        };

        portSync = {
          address = mkOption {
            type = types.str;
            default = "127.0.0.1";
            description = "Address of the qBittorrent WebUI.";
          };

          port = mkOption {
            type = types.port;
            default = 8081;
            description = "Port of the qBittorrent WebUI.";
          };

          username = mkOption {
            type = types.str;
            default = "admin";
            description = "qBittorrent WebUI username for port sync.";
          };

          passwordFile = mkOption {
            type = types.str;
            description = "Path to a file containing the plaintext qBittorrent WebUI password.";
          };
        };
      };

      config = mkIf cfg.enable (
        lib.mkMerge [
          {
            sops.secrets = {
              "services/pia/username" = { };
              "services/pia/password" = { };
            };

            services.resolved.enable = lib.mkDefault true;
            networking = {
              firewall = {
                checkReversePath = lib.mkForce "loose";
                trustedInterfaces = lib.optional withQbt cfg.interface;
              };

              nftables = {
                enable = true;
                checkRuleset = false;
                tables."pia-kill-switch" = mkIf withQbt {
                  family = "inet";
                  content = ''
                    chain output {
                      type filter hook output priority filter; policy accept;
                      oifname "lo" accept
                      meta mark ${toString cfg.routeTable} accept
                      meta skuid "${qbtUser}" oifname "${cfg.interface}" accept
                      meta skuid "${qbtUser}" drop
                    }
                  '';
                };
              };
            };

            systemd.services.qbittorrent.serviceConfig = mkIf withQbt {
              PrivateMounts = true;
              BindReadOnlyPaths = [ "/run/pia/resolv.conf:/etc/resolv.conf" ];
            };

            systemd.timers.pia-port-forward = mkIf withQbt {
              description = "Periodically renew PIA port forwarding lease";
              partOf = [ "pia-connect.service" ];

              timerConfig = {
                OnActiveSec = "14min";
                OnUnitActiveSec = "14min";
              };
            };
          }

          {
            systemd.services =
              listToAttrs (
                map (svcName: {
                  name = svcName;
                  value = {
                    after = [ "pia-connect.service" ];
                    requires = [ "pia-connect.service" ];
                    partOf = [ "pia-connect.service" ];
                  };
                }) cfg.boundServices
              )
              // {
                pia-connect = {
                  description = "PIA WireGuard VPN connection";
                  wantedBy = lib.optional (cfg.boundServices != [ ]) "multi-user.target";
                  after = [
                    "network-online.target"
                    "sops-install-secrets.service"
                  ];
                  wants = [
                    "network-online.target"
                  ]
                  ++ lib.optionals withQbt [
                    "pia-port-forward.timer"
                    "pia-sync-port.service"
                  ];

                  serviceConfig = baseHardening // {
                    Type = "oneshot";
                    RemainAfterExit = true;
                    RuntimeDirectory = "pia";
                    RuntimeDirectoryMode = "0700";
                    ExecStart = getExe connectScript;
                    ExecStop = getExe disconnectScript;
                    CapabilityBoundingSet = "CAP_NET_ADMIN";
                    RestrictAddressFamilies = "AF_INET AF_INET6 AF_UNIX AF_NETLINK";
                    ProtectSystem = "strict";
                    ProtectHome = true;
                  };
                };
              }
              // lib.optionalAttrs withQbt {
                pia-port-forward = {
                  description = "Renew PIA port forwarding lease";
                  after = [ "pia-connect.service" ];
                  requires = [ "pia-connect.service" ];

                  serviceConfig = baseHardening // {
                    Type = "oneshot";
                    ExecStart = getExe portForwardScript;
                    ExecStartPost = getExe syncPortScript;
                    # CAP_DAC_READ_SEARCH: read the qbt WebUI password (sops secret owned by qbittorrent user)
                    CapabilityBoundingSet = "CAP_DAC_READ_SEARCH";
                    RestrictAddressFamilies = "AF_INET AF_INET6 AF_UNIX";
                  };
                };

                pia-sync-port = {
                  description = "Sync PIA forwarded port to qBittorrent";
                  after = [ "pia-connect.service" ] ++ map (s: "${s}.service") cfg.boundServices;
                  requires = [ "pia-connect.service" ] ++ map (s: "${s}.service") cfg.boundServices;
                  serviceConfig = baseHardening // {
                    Type = "oneshot";
                    ExecStart = getExe syncPortScript;
                    # CAP_DAC_READ_SEARCH: read the qbt WebUI password (sops secret owned by qbittorrent user)
                    CapabilityBoundingSet = "CAP_DAC_READ_SEARCH";
                    RestrictAddressFamilies = "AF_INET AF_INET6 AF_UNIX";
                  };
                };
              };
          }
        ]
      );
    };
}
