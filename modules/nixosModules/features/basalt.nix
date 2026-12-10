{
  flake.nixosModules.basalt =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        concatStringsSep
        escapeShellArg
        mkEnableOption
        mkIf
        mkMerge
        mkOption
        optional
        optionalAttrs
        types
        ;

      cfg = config.basalt;
      inherit (cfg) service;

      stateDir = "/var/lib/basalt";
      runtimeDir = "/run/basalt";

      # Runs the server in bubblewrap with its own network namespace; the host-side socat proxy
      # is the only way in, forwarding to a bridge socket inside the sandbox.
      sandbox = pkgs.writeShellApplication {
        name = "basalt-sandbox";
        runtimeInputs = with pkgs; [
          bubblewrap
          coreutils
          socat
        ];
        # The inner script takes positional parameters; shellcheck reads the single-quoted string.
        excludeShellChecks = [ "SC2016" ];
        text = ''
          root=${escapeShellArg (toString cfg.package)}
          config=${escapeShellArg service.configFile}
          host=${escapeShellArg service.host}
          port=${toString service.port}
          state=${escapeShellArg stateDir}
          runtime=${escapeShellArg runtimeDir}
          config_dir=$(dirname -- "$config")
          totals="$state/totals.json"
          umask 077

          bridge=$(mktemp -d "$runtime/bridge.XXXXXXXX")
          proxy_pid=""
          sandbox_pid=""
          cleanup() {
              if [[ -n "$proxy_pid" ]]; then kill "$proxy_pid" 2>/dev/null || true; fi
              if [[ -n "$sandbox_pid" ]]; then kill "$sandbox_pid" 2>/dev/null || true; fi
              rm -f -- "$bridge/api.sock"
              rmdir -- "$bridge" 2>/dev/null || true
          }
          trap cleanup EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT

          # Accepts connections on the configured address and forwards them to the bridge socket.
          socat "TCP-LISTEN:$port,bind=$host,reuseaddr,fork" "UNIX-CONNECT:$bridge/api.sock" &
          proxy_pid=$!

          # Private filesystem, network, process and IPC namespaces. No desktop sockets.
          bwrap \
              --unshare-user --disable-userns --unshare-pid --unshare-net \
              --unshare-ipc --unshare-uts --unshare-cgroup-try \
              --cap-drop ALL --new-session --die-with-parent \
              --clearenv \
              --ro-bind /nix/store /nix/store \
              --ro-bind-try /etc/passwd /etc/passwd \
              --ro-bind-try /etc/group /etc/group \
              --ro-bind-try /etc/localtime /etc/localtime \
              --ro-bind-try /etc/os-release /etc/os-release \
              --ro-bind-try /etc/nvidia /etc/nvidia \
              --ro-bind /sys /sys \
              --proc /proc --dev /dev --tmpfs /dev/shm \
              --dev-bind /dev/nvidia0 /dev/nvidia0 \
              --dev-bind /dev/nvidiactl /dev/nvidiactl \
              --dev-bind /dev/nvidia-uvm /dev/nvidia-uvm \
              --dev-bind-try /dev/nvidia-uvm-tools /dev/nvidia-uvm-tools \
              --tmpfs /tmp --tmpfs /run \
              --ro-bind-try /run/opengl-driver /run/opengl-driver \
              --bind "$state" "$state" \
              --ro-bind "$config_dir" "$config_dir" \
              --bind "$bridge" /bridge \
              --setenv HOME "$state" \
              --setenv USER ${escapeShellArg service.user} \
              --setenv PATH "$root/bin:${pkgs.coreutils}/bin:${pkgs.bash}/bin:${pkgs.socat}/bin" \
              --setenv LD_LIBRARY_PATH /run/opengl-driver/lib \
              --setenv XDG_CACHE_HOME "$state/.cache" \
              --setenv TMPDIR /tmp \
              --setenv LANG C.UTF-8 \
              --setenv PYTHONUNBUFFERED 1 \
              --chdir "$config_dir" \
              ${pkgs.bash}/bin/bash -c '
                  set -e
                  umask 077
                  port=$1
                  root=$2
                  config=$3
                  totals=$4
                  shift 4
                  ${pkgs.socat}/bin/socat UNIX-LISTEN:/bridge/api.sock,mode=0600,fork TCP4:127.0.0.1:"$port" &
                  exec "$root/bin/basalt" serve --config "$config" --host 127.0.0.1 --port "$port" --totals-file "$totals" "$@"
              ' basalt-sandbox "$port" "$root" "$config" "$totals" ${concatStringsSep " " (map escapeShellArg service.extraArgs)} &
          sandbox_pid=$!

          # If either the host proxy or sandbox exits, stop the other one.
          wait -n "$proxy_pid" "$sandbox_pid"
        '';
      };
    in
    {
      options.basalt = {
        enable = mkEnableOption "the Basalt-RTX40 inference engine for NVIDIA Ada GPUs";

        package = mkOption {
          type = types.package;
          default = pkgs.basalt-rtx40;
          defaultText = lib.literalExpression "pkgs.basalt-rtx40";
          description = "The Basalt-RTX40 package to install.";
        };

        service = {
          enable = mkEnableOption "the Basalt-RTX40 server as a system service";

          configFile = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              Absolute path to the `basalt_config.json` the service serves, with its model packs
              beside it. Required when the service is enabled.
            '';
          };

          host = mkOption {
            type = types.str;
            default = "127.0.0.1";
            description = "Address the HTTP server listens on.";
          };

          port = mkOption {
            type = types.port;
            default = 8080;
            description = "Port the HTTP server listens on.";
          };

          user = mkOption {
            type = types.str;
            default = "bastian";
            description = ''
              User the server runs as. It needs read access to the model packs and the config
              file, and write access to its state directory.
            '';
          };

          group = mkOption {
            type = types.str;
            default = service.user;
            description = "Group the server runs as.";
          };

          extraArgs = mkOption {
            type = types.listOf types.str;
            default = [ ];
            description = "Extra words passed to `basalt serve` after its server options.";
          };
        };
      };

      config = mkIf cfg.enable (mkMerge [
        {
          assertions = [
            {
              assertion = !service.enable || service.configFile != null;
              message = "basalt.service.configFile must name the JSON file the service serves.";
            }
          ];

          environment.systemPackages = [ cfg.package ];

          systemd.services.basalt = mkIf service.enable {
            description = "Basalt-RTX40 inference server";
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
              "nvidia-persistenced.service"
            ];

            serviceConfig = {
              ExecStart = lib.getExe sandbox;

              inherit (service) user group;

              # The server keeps its engine log and conversation tier under $HOME/.cache/basalt.
              StateDirectory = "basalt";
              RuntimeDirectory = "basalt";

              Restart = "on-failure";
              RestartSec = 10;

              # A model can take minutes to load; systemd's default start timeout would kill it.
              TimeoutStartSec = "30min";

              # The GPU device nodes appear with the driver, not at unit start.
              SupplementaryGroups = optional config.hardware.graphics.enable "video";

              # The sandbox binds the model packs read-only and the state directory writable, needs
              # the NVIDIA device nodes, and has no network of its own.
              NoNewPrivileges = true;
              CapabilityBoundingSet = "";
              ProtectSystem = "strict";
              ProtectHome = "read-only";
              PrivateTmp = true;
              PrivateIPC = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectKernelLogs = true;
              ProtectControlGroups = true;
              ProtectClock = true;
              ProtectHostname = true;
              LockPersonality = true;
              RestrictRealtime = true;
              RestrictSUIDSGID = true;
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_INET6"
                "AF_NETLINK"
                "AF_UNIX"
              ];
              SystemCallArchitectures = "native";
              DevicePolicy = "closed";
              DeviceAllow = [ "char-nvidia* rw" ];
            };
          };
        }

        # The root is a tmpfs on the preservation hosts: the server's state has to survive a reboot.
        (optionalAttrs (options ? persistence) {
          persistence.directories = optional service.enable {
            directory = "/var/lib/basalt";
            inherit (service) user group;
          };
        })
      ]);
    };
}
