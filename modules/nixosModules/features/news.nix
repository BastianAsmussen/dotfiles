{
  inputs,
  ...
}:
{
  flake.nixosModules.news =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        getExe
        getExe'
        mkEnableOption
        mkIf
        mkMerge
        mkOption
        types
        ;

      cfg = config.newsSync;

      # The receiver mirrors the pusher's feed layout for the website.
      inherit (cfg) remoteDir;

      pushScript = pkgs.writeShellScript "news-sync-push" ''
        set -euo pipefail

        key="${config.sops.secrets.${cfg.push.sshKeySecret}.path}"
        src="${cfg.push.feedFile}"

        if [ -f "$src" ]; then
          ${getExe pkgs.openssh} \
            -o StrictHostKeyChecking=accept-new \
            -o ConnectTimeout=5 \
            -o BatchMode=yes \
            -i "$key" \
            "${cfg.push.sshUser}@${cfg.push.mirrorHost}" \
            "news.json" < "$src"
        fi
      '';

      # The forced command only accepts the feed file.
      receiveScript = pkgs.writeShellScript "news-sync-receive" ''
        set -euo pipefail

        case "''${SSH_ORIGINAL_COMMAND:-}" in
          news.json)
            dst="${remoteDir}/''${SSH_ORIGINAL_COMMAND}"
            tmp="$dst.tmp"
            trap '${getExe' pkgs.coreutils "rm"} -f "$tmp"' EXIT

            # Rename uploads into place atomically.
            ${getExe' pkgs.coreutils "install"} -m 0644 /dev/stdin "$tmp"
            ${getExe' pkgs.coreutils "mv"} -f "$tmp" "$dst"
            ;;
          *)
            echo "error: unsupported news-sync command" >&2
            exit 1
            ;;
        esac
      '';
    in
    {
      options.newsSync = {
        remoteDir = mkOption {
          type = types.str;
          default = "/var/lib/news";
          description = ''
            Directory the receiver stores the synced feed in. The website
            reads "<remoteDir>/news.json".
          '';
        };

        push = {
          enable = mkEnableOption "running the news pass in the agent box and pushing its feed to the mirror host";

          mirrorHost = mkOption {
            type = types.str;
            default = "10.10.0.1";
            description = "WireGuard IP of the host receiving the feed.";
          };

          sshUser = mkOption {
            type = types.str;
            default = "news-sync";
            description = "Remote SSH user used to push feed files.";
          };

          sshKeySecret = mkOption {
            type = types.str;
            default = "hosts/epsilon/news-sync-ssh-private-key";
            description = "SOPS secret containing the SSH private key used to push the feed.";
          };

          feedFile = mkOption {
            type = types.str;
            default = "${config.agentBox.workspace}/news/out/news.json";
            defaultText = lib.literalExpression ''"''${config.agentBox.workspace}/news/out/news.json"'';
            description = ''
              Host path of the feed `news publish` writes in the agent box's
              news workspace. The website and the push both read it.
            '';
          };

          interval = mkOption {
            type = types.ints.positive;
            default = 300;
            description = "Seconds between feed pushes.";
          };

        };

        receive = {
          enable = mkEnableOption "receiving the synced news feed and exposing it to the website";

          sourceHost = mkOption {
            type = types.str;
            default = "10.10.0.2";
            description = "WireGuard IP of the host allowed to push the feed.";
          };

          sshGroup = mkOption {
            type = types.str;
            default = "news-sync";
            description = "System group owning the receive directory.";
          };

          authorizedKeys = mkOption {
            type = types.listOf types.str;
            default = [ ];
            description = "SSH public keys allowed to push the feed (from the primary host).";
          };
        };
      };

      config = mkMerge [
        (mkIf cfg.push.enable (
          {
            services.website.newsFile = cfg.push.feedFile;

            programs.ssh.knownHosts."eta-wg-news" = {
              hostNames = [ cfg.push.mirrorHost ];
              publicKey = inputs.nix-secrets.hosts.eta.ssh-public-key;
            };

            sops.secrets.${cfg.push.sshKeySecret} = {
              mode = "0400";
            };

            systemd = {
              services.news-sync = {
                description = "Push news feed to mirror host";
                after = [
                  "network-online.target"
                  "wireguard-wg0.service"
                ];

                wants = [ "network-online.target" ];
                serviceConfig = {
                  Type = "oneshot";
                  ExecStart = pushScript;
                };
              };

              timers.news-sync = {
                description = "Periodic news feed push to mirror host";
                wantedBy = [ "timers.target" ];

                timerConfig = {
                  OnBootSec = "2min";
                  OnUnitActiveSec = "${toString cfg.push.interval}s";
                };
              };
            };
          }
          // lib.optionalAttrs (options ? agentBox) {
            # The pass runs in the agent box, which shares its workspace with this host.
            agentBox.guest =
              { config, ... }:
              {
                imports = [ inputs.news.nixosModules.default ];

                services.news = {
                  enable = true;
                  inherit (config.agentBoxGuest) user;
                  workspace = "${config.agentBoxGuest.contract.AGENT_WORKSPACE}/news";
                  datasourceTokenFile = "${config.agentBoxGuest.contract.AGENT_CREDENTIALS_DIR}/PROMETHEUS_DATASOURCE_TOKEN";
                };
              };
          }
        ))

        (mkIf cfg.receive.enable {
          users = {
            groups.${cfg.receive.sshGroup} = { };

            users.news-sync = {
              description = "News feed receiver";
              isSystemUser = true;
              createHome = false;
              group = cfg.receive.sshGroup;
              useDefaultShell = true;
              hashedPassword = "*";

              openssh.authorizedKeys.keys = map (
                key: ''restrict,from="${cfg.receive.sourceHost}",command="${receiveScript}" ${key}''
              ) cfg.receive.authorizedKeys;
            };
          };

          # Keep this rule consistent with preservation.
          systemd.tmpfiles.rules = [
            "d ${remoteDir} 0755 news-sync ${cfg.receive.sshGroup} -"
          ];

          services.website.newsFile = "${remoteDir}/news.json";

          # Preserve the feed with receive-user ownership.
          persistence.directories = [
            {
              directory = remoteDir;
              user = "news-sync";
              group = cfg.receive.sshGroup;
              mode = "0755";
            }
          ];
        })
      ];
    };
}
