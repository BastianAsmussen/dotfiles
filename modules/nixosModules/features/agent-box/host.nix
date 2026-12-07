# An isolated nspawn container for long-running autonomous agents.
{ self, inputs, ... }:
{
  flake.nixosModules.agentBox =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        all
        attrNames
        attrValues
        genAttrs
        mapAttrsToList
        mkEnableOption
        mkIf
        mkMerge
        mkOption
        optional
        optionalAttrs
        optionals
        stringLength
        types
        ;

      cfg = config.agentBox;
      inherit (cfg) companion;

      iface = "ve-${cfg.name}";
      owner = cfg.workspaceOwner;
      persisted = config.persistence.enable or false;

      inherit (pkgs.stdenv.hostPlatform) system;
      bridgePackage = inputs.prometheus.packages.${system}.prometheus-bridge;
      bridgeDir = companion.bridge;
      inboxDir = companion.inbox;
      speaks = companion.voice.piperVoice != null;
      listens = companion.voice.whisperModel != null;

      # Reads text on standard input aloud. Run by the bridge helper, never by the box.
      speak = pkgs.writeShellApplication {
        name = "agent-speak";
        runtimeInputs = [
          pkgs.piper-tts
          pkgs.pipewire
        ];
        text = ''
          piper --model ${lib.escapeShellArg (toString companion.voice.piperVoice)} --output-raw \
            | pw-play --format s16 --rate 22050 --channels 1 -
        '';
      };

      # One capture of the screen, with the text its OCR found, left where the box can read it
      # (and cannot write): run it from a key binding when you want her to see what you see.
      screen = pkgs.writeShellApplication {
        name = "agent-screen";
        # The jq programs are single-quoted on purpose: `$id` is jq's, not the shell's.
        excludeShellChecks = [ "SC2016" ];
        runtimeInputs = with pkgs; [
          coreutils
          findutils
          grim
          jq
          tesseract
        ];
        text = ''
          dir=${lib.escapeShellArg "${inboxDir}/screen"}
          ts=$(date +%s%3N)
          png="$dir/$ts.png"
          grim "$png"
          text=$(tesseract "$png" - 2>/dev/null | head -c 8000 || true)
          jq -n --arg id "s$ts" --argjson ts "$ts" --arg image "$ts.png" --arg text "$text" \
            '{v: 1, id: $id, ts: $ts, type: "screen", image: $image, text: $text}' > "$dir/.$ts.tmp"
          mv "$dir/.$ts.tmp" "$dir/$ts-screen.json"
          # A capture is only for the next few minutes.
          find "$dir" -type f -mmin +${toString companion.screen.keepMinutes} -delete
        '';
      };

      # Records a few seconds, transcribes them on this machine, and leaves the words for her.
      listen = pkgs.writeShellApplication {
        name = "agent-listen";
        excludeShellChecks = [ "SC2016" ];
        runtimeInputs = with pkgs; [
          coreutils
          jq
          pipewire
          whisper-cpp
        ];
        text = ''
          seconds=''${1:-8}
          dir=${lib.escapeShellArg "${inboxDir}/voice"}
          ts=$(date +%s%3N)
          wav=$(mktemp --suffix=.wav)
          trap 'rm -f "$wav"' EXIT
          timeout -s INT "$seconds" pw-record --rate 16000 --channels 1 "$wav" || true
          text=$(whisper-cli -m ${lib.escapeShellArg (toString companion.voice.whisperModel)} -f "$wav" -nt 2>/dev/null | tr -s '[:space:]' ' ' | head -c 8000 || true)
          [ -n "''${text// /}" ] || exit 0
          jq -n --arg id "v$ts" --argjson ts "$ts" --arg text "$text" \
            '{v: 1, id: $id, ts: $ts, type: "utterance", text: $text, wake_word: false}' > "$dir/.$ts.tmp"
          mv "$dir/.$ts.tmp" "$dir/$ts-voice.json"
        '';
      };

      # Everything except the public internet.
      privateRanges = lib.concatStringsSep ", " [
        "0.0.0.0/8"
        "10.0.0.0/8"
        "100.64.0.0/10"
        "127.0.0.0/8"
        "169.254.0.0/16"
        "172.16.0.0/12"
        "192.168.0.0/16"
        "224.0.0.0/4"
        "240.0.0.0/4"
      ];
    in
    {
      options.agentBox = {
        enable = mkEnableOption "an isolated container for autonomous agents";

        name = mkOption {
          type = types.str;
          default = "agents";
          description = "Container and machine name; the host interface is `ve-<name>`.";
        };

        hostAddress = mkOption {
          type = types.str;
          default = "10.233.1.1";
          description = "Host end of the container's veth link.";
        };

        localAddress = mkOption {
          type = types.str;
          default = "10.233.1.2";
          description = "Container end of the veth link.";
        };

        workspace = mkOption {
          type = types.str;
          default = "/srv/agents";
          description = "Host directory shared with the agent as `~/workspace`, mounted nosuid and nodev.";
        };

        workspaceOwner = mkOption {
          type = types.str;
          default = config.preferences.user.name;
          description = "Host user who owns the workspace. The agent's files appear as theirs.";
        };

        credentials = mkOption {
          type = types.attrsOf types.str;
          default = {
            LLM_API_KEY = "agents/llm-api-key";
          };
          example = {
            DISCORD_TOKEN = "agents/discord-token";
          };
          description = "Credentials handed to the agent. Keys are environment variable names, values are sops secret names.";
        };

        guest = mkOption {
          type = types.deferredModule;
          default = { };
          description = "Extra NixOS configuration for the container, such as `agentBoxGuest` settings.";
        };

        companion = {
          enable = mkEnableOption "Big Fat Fish, the companion, in the box, with a file bridge to this desktop";

          bridge = mkOption {
            type = types.str;
            default = "${cfg.workspace}/.bridge";
            defaultText = lib.literalExpression ''"''${config.agentBox.workspace}/.bridge"'';
            description = ''
              Host directory the box writes notifications into and reads receipts from. It must be
              inside the workspace, so the box sees it at `~/workspace/.bridge`. Create a file
              called `KILL` in it (`just agent-stop`) and she stops waking until it is removed.
            '';
          };

          inbox = mkOption {
            type = types.str;
            default = "/srv/agents-bridge/in";
            description = ''
              Host directory the helpers on this machine write what you said and what is on your
              screen into. The box gets it read-only at `~/bridge-in`, so nothing inside it can
              forge what you said or showed. It is deliberately not inside the workspace.
            '';
          };

          perHour = mkOption {
            type = types.ints.positive;
            default = 12;
            description = "Notifications the bridge helper shows per hour; critical ones may use twice that.";
          };

          screen.keepMinutes = mkOption {
            type = types.ints.positive;
            default = 10;
            description = "How long a screen capture is kept on this machine before `agent-screen` deletes it.";
          };

          voice = {
            whisperModel = mkOption {
              type = types.nullOr types.path;
              default = null;
              description = "A whisper.cpp model file. Set it to install `agent-listen`, which transcribes on this machine.";
            };

            piperVoice = mkOption {
              type = types.nullOr types.path;
              default = null;
              description = "A Piper voice (`.onnx`). Set it and the bridge helper speaks what she says aloud.";
            };
          };
        };

        web = {
          enable = mkEnableOption "the web interface to the box: a gateway and a hosted worker inside it, reached on this machine's loopback";

          port = mkOption {
            type = types.port;
            default = 8085;
            description = "Loopback port on this machine that is forwarded to the gateway inside the box.";
          };
        };

        limits = {
          cpuWeight = mkOption {
            type = types.ints.between 1 10000;
            default = 20;
            description = "CPU weight of the container relative to the default of 100.";
          };

          ioWeight = mkOption {
            type = types.ints.between 1 10000;
            default = 20;
            description = "IO weight of the container relative to the default of 100.";
          };

          memoryHigh = mkOption {
            type = types.str;
            default = "50%";
            description = "Memory use above which the container is throttled.";
          };

          memoryMax = mkOption {
            type = types.str;
            default = "60%";
            description = "Hard memory limit of the container.";
          };

          tasksMax = mkOption {
            type = types.ints.positive;
            default = 4096;
            description = "Maximum number of tasks in the container.";
          };
        };
      };

      config = mkIf cfg.enable (mkMerge [
        (optionalAttrs (options ? persistence) {
          persistence = {
            # Hide container roots from host users; nspawn owns what's inside.
            directoriesWithMode."/var/lib/nixos-containers".mode = "0700";

            directories = [
              {
                directory = cfg.workspace;
                user = owner;
                group = owner;
                mode = "0750";
                mountOptions = [
                  "bind"
                  "X-fstrim.notrim"
                  "nosuid"
                  "nodev"
                ];
              }
            ]
            ++ optional companion.enable {
              directory = inboxDir;
              user = owner;
              group = owner;
              mode = "0750";
            };
          };
        })

        (mkIf cfg.web.enable {
          # The page is opened on this machine's own loopback and nowhere else: the socket listens
          # on 127.0.0.1 and ::1, and hands each connection to the gateway inside the box. The box
          # cannot start anything toward the host, so this is a one-way door that you hold.
          systemd.sockets.agent-web-proxy = {
            description = "Loopback door to the agent box's web interface";
            wantedBy = [ "sockets.target" ];
            listenStreams = [
              "127.0.0.1:${toString cfg.web.port}"
              "[::1]:${toString cfg.web.port}"
            ];
          };

          systemd.services.agent-web-proxy = {
            description = "Forward the agent box's web interface to loopback";
            after = [ "container@${cfg.name}.service" ];
            serviceConfig = {
              ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd ${cfg.localAddress}:${toString cfg.web.port}";
              DynamicUser = true;
              PrivateTmp = true;
              NoNewPrivileges = true;
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_INET6"
              ];
            };
          };
        })

        (mkIf companion.enable {
          # The bridge sits in the workspace the box already shares. The inbox does not: it is
          # written by this machine only, and the box mounts it read-only.
          systemd.tmpfiles.rules = [
            "d ${bridgeDir} 0750 ${owner} ${owner} -"
            "d ${inboxDir} 0750 ${owner} ${owner} -"
            "d ${inboxDir}/screen 0750 ${owner} ${owner} -"
            "d ${inboxDir}/voice 0750 ${owner} ${owner} -"
          ];

          environment.systemPackages = [
            screen
          ]
          ++ optional listens listen;

          # Shows what the box leaves in the bridge as desktop notifications (and speech, when a
          # voice is set). A user service, so it reaches this session's notification daemon; it
          # starts no shell, rate-limits, and moves anything it refuses aside.
          systemd.user.services.agent-bridge = {
            description = "Delivers the agent box companion's notifications to the desktop";
            wantedBy = [ "graphical-session.target" ];
            partOf = [ "graphical-session.target" ];
            after = [ "graphical-session.target" ];
            path = [ pkgs.libnotify ];

            serviceConfig = {
              ExecStart = lib.escapeShellArgs (
                [
                  (lib.getExe bridgePackage)
                  "--bridge"
                  bridgeDir
                  "--allow"
                  (if speaks then "notify,speak" else "notify")
                  "--per-hour"
                  (toString companion.perHour)
                ]
                # Last: it takes the rest of the command line as the program and its arguments.
                ++ optionals speaks [
                  "--speak-cmd"
                  (lib.getExe speak)
                ]
              );
              Restart = "on-failure";
              RestartSec = "5s";
              NoNewPrivileges = true;
              PrivateTmp = true;
              RestrictAddressFamilies = [ "AF_UNIX" ];
              MemoryMax = "128M";
              TasksMax = 32;
            };
          };
        })

        (mkIf (!persisted) {
          systemd.tmpfiles.rules = [
            "d /var/lib/nixos-containers 0700 root root -"
            "d ${cfg.workspace} 0750 ${owner} ${owner} -"
          ];

          # Container root can create root-owned files through the idmapped mount.
          fileSystems.${cfg.workspace} = {
            device = cfg.workspace;
            fsType = "none";
            options = [
              "bind"
              "nosuid"
              "nodev"
              "x-mount.mkdir"
            ];
          };
        })

        {
          assertions = [
            {
              # Longer names get a truncated interface the firewall won't match.
              assertion = stringLength cfg.name <= 11;
              message = "agentBox.name must be at most 11 characters.";
            }
            {
              assertion = all (name: builtins.match "[A-Z_][A-Z0-9_]*" name != null) (attrNames cfg.credentials);
              message = "agentBox.credentials keys must be uppercase environment variable names.";
            }
            {
              # The box reaches the bridge through the workspace it already shares.
              assertion = !companion.enable || lib.hasPrefix "${cfg.workspace}/" bridgeDir;
              message = "agentBox.companion.bridge must be inside agentBox.workspace.";
            }
            {
              # The inbox is read-only in the box only if it is not part of what is shared writable.
              assertion =
                !companion.enable || !(lib.hasPrefix "${cfg.workspace}/" inboxDir || inboxDir == cfg.workspace);
              message = "agentBox.companion.inbox must be outside agentBox.workspace, or the box could write to it.";
            }
          ];

          containers.${cfg.name} = {
            autoStart = true;
            privateNetwork = true;
            privateUsers = "pick";
            inherit (cfg) hostAddress localAddress;

            # Host switches must not kill running agents; `just agent-reload` applies changes.
            restartIfChanged = false;

            extraFlags = [
              "--bind=${cfg.workspace}:/home/agent/workspace:idmap"
            ]
            # Read-only: what you said and showed, which nothing in the box may forge.
            ++ optional companion.enable "--bind-ro=${inboxDir}:/home/agent/bridge-in:idmap"
            ++ mapAttrsToList (
              name: secret: "--load-credential=${name}:${config.sops.secrets.${secret}.path}"
            ) cfg.credentials;

            config = {
              imports = [
                self.nixosModules.agentBoxGuest
                cfg.guest
              ];

              agentBoxGuest = {
                credentials = attrNames cfg.credentials;

                companion = {
                  inherit (companion) enable;
                  bridge = "/home/agent/workspace${lib.removePrefix cfg.workspace bridgeDir}";
                  bridgeIn = "/home/agent/bridge-in";
                  voice = speaks || listens;
                };

                web = {
                  inherit (cfg.web) enable port;
                };
              };

              # Her quiet hours and her day's rice are local time, which the box must share.
              time.timeZone = lib.mkIf (config.time.timeZone != null) (lib.mkDefault config.time.timeZone);
            };
          };

          # nspawn reads these as root and passes copies in as credentials.
          sops.secrets = genAttrs (attrValues cfg.credentials) (_: { });

          systemd.services."container@${cfg.name}".serviceConfig = {
            CPUWeight = cfg.limits.cpuWeight;
            IOWeight = cfg.limits.ioWeight;
            MemoryHigh = cfg.limits.memoryHigh;
            MemoryMax = cfg.limits.memoryMax;
            TasksMax = cfg.limits.tasksMax;
          };

          networking = {
            nat = {
              enable = true;
              internalInterfaces = [ iface ];
            };

            nftables = {
              enable = true;

              # Scoped to the container's interface, so podman, libvirt and PIA are untouched.
              tables.agent-box = {
                family = "inet";
                content = ''
                  chain input {
                    type filter hook input priority filter; policy accept;
                    iifname "${iface}" ct state established,related accept
                    iifname "${iface}" drop
                  }

                  chain forward {
                    type filter hook forward priority filter; policy accept;
                    iifname "${iface}" meta nfproto ipv6 drop
                    iifname "${iface}" ip daddr { ${privateRanges} } drop
                    oifname "${iface}" ct state established,related accept
                    oifname "${iface}" drop
                  }
                '';
              };
            };
          };
        }
      ]);
    };
}
