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

      # Declared settings become a file under the state directory so relative model paths resolve
      # beside it; a configFile path is used as given.
      settingsFile =
        if service.settings != null then
          pkgs.writeText "basalt_config.json" (builtins.toJSON service.settings)
        else
          null;
      configPath =
        if settingsFile != null then
          "${stateDir}/basalt_config.json"
        else if service.configFile != null then
          service.configFile
        else
          "";

      configBind = lib.optionalString (settingsFile == null) ''--ro-bind "$config_dir" "$config_dir"'';

      # Writes the declared config into the state directory and gives the service a key so a
      # worker can authenticate to it. Created once and kept with the rest of the state; the
      # service user owns both.
      prepare = pkgs.writeShellApplication {
        name = "basalt-prepare";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          set -euo pipefail
          umask 077
          key=${escapeShellArg service.apiKeyFile}
          mkdir -p "$(dirname -- "$key")"
          if [ ! -s "$key" ]; then
            head -c 32 /dev/urandom | base64 > "$key"
          fi
          ${lib.optionalString (settingsFile != null) ''
            install -m 0600 ${escapeShellArg (toString settingsFile)} ${escapeShellArg configPath}
          ''}
        '';
      };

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
          config=${escapeShellArg configPath}
          host=${escapeShellArg service.host}
          port=${toString service.port}
          state=${escapeShellArg stateDir}
          runtime=${escapeShellArg runtimeDir}
          key=${escapeShellArg service.apiKeyFile}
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
              --unshare-user --unshare-pid --unshare-net \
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
              ${configBind} \
              --bind "$bridge" /bridge \
              --setenv HOME "$state" \
              --setenv USER ${escapeShellArg service.user} \
              --setenv PATH "$root/bin:${pkgs.coreutils}/bin:${pkgs.bash}/bin:${pkgs.socat}/bin" \
              --setenv LD_LIBRARY_PATH "/run/opengl-driver/lib:${pkgs.cudaPackages.libcublas.lib}/lib:${pkgs.cudaPackages.cuda_cudart}/lib" \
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
                  key=$5
                  shift 5
                  ${pkgs.socat}/bin/socat UNIX-LISTEN:/bridge/api.sock,mode=0600,fork TCP4:127.0.0.1:"$port" &
                  exec "$root/bin/basalt" serve --config "$config" --host 127.0.0.1 --port "$port" --totals-file "$totals" --api-key-file "$key" "$@"
              ' basalt-sandbox "$port" "$root" "$config" "$totals" "$key" ${concatStringsSep " " (map escapeShellArg service.extraArgs)} &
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

          autostart = mkOption {
            type = types.bool;
            default = true;
            description = "Whether to start the Basalt server automatically at boot.";
          };

          configFile = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              Absolute path to a `basalt_config.json` the service serves, with its model packs
              beside it. Set either this or `settings`.
            '';
          };

          settings = mkOption {
            type = types.nullOr (pkgs.formats.json { }).type;
            default = null;
            description = ''
              The basalt JSON configuration, declared in Nix and rendered to
              `${stateDir}/basalt_config.json` for the service. Relative model paths resolve
              inside `${stateDir}`, so packs sit in `${stateDir}/models`. Set either this or
              `configFile`.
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

          apiKeyFile = mkOption {
            type = types.str;
            default = "${stateDir}/api-key";
            description = ''
              File whose first line is the API key basalt requires. It is created with a random key
              when missing and must be inside the state directory so the sandbox can read it.
            '';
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
              assertion = !service.enable || ((service.configFile != null) != (service.settings != null));
              message = "basalt.service must set exactly one of configFile or settings.";
            }
            {
              assertion = !service.enable || lib.hasPrefix "${stateDir}/" service.apiKeyFile;
              message = "basalt.service.apiKeyFile must be inside ${stateDir} so the sandbox can read it.";
            }
          ];

          environment.systemPackages = [ cfg.package ];

          systemd.services.basalt = mkIf service.enable {
            description = "Basalt-RTX40 inference server";
            wantedBy = optional service.autostart "multi-user.target";

            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
              "nvidia-persistenced.service"
            ];

            serviceConfig = {
              ExecStartPre = lib.getExe prepare;
              ExecStart = lib.getExe sandbox;

              User = service.user;
              Group = service.group;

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
              # ProtectHostname, ProtectKernelTunables and ProtectKernelLogs break bwrap's fresh
              # /proc mount inside its user namespace. The sandbox provides its own /proc.
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              ProtectClock = true;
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
            inherit (service) user group;

            directory = "/var/lib/basalt";
          };
        })
      ]);
    };
}
