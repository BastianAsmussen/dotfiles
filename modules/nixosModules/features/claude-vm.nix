{ inputs, self, ... }:
{
  flake.nixosModules.claudeVm =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        mkOption
        mkIf
        mkForce
        types
        ;

      cfg = config.claudeVm;

      user = config.preferences.user.name;
      owner = config.users.users.${user};

      inherit (owner) group;

      persisted = config.persistence.enable or false;

      vm = "microvm@claude.service";
      tap = "vm-claude";

      host = "172.30.94.1";
      guest = "172.30.94.2";

      vpn = config.pia.interface;
      table = toString config.pia.routeTable;

      network = "claude-network.service";
      ip = "${pkgs.iproute2}/bin/ip";

      rule = "priority 89 iif ${tap} lookup ${table}";
      reject = "priority 90 iif ${tap} unreachable";

      removeRules = pkgs.writeShellScript "claude-network-down" ''
        ${ip} rule del ${rule} 2>/dev/null || true
        ${ip} rule del ${reject} 2>/dev/null || true
      '';

      client = pkgs.writeShellApplication {
        name = "claude-vm";
        runtimeInputs = with pkgs; [
          openssh
          systemd
          coreutils
          wl-clipboard
          tmux
        ];

        text = ''
          usage() {
            cat <<'EOF'
          Usage: claude-vm [attach|shell|check|image] [arguments]
                 claude-vm -- [Claude arguments...]

            attach  Attach to the persistent Claude session (default)
                    Arguments are used only when creating a session
            shell   Open a login shell in the VM workspace
            check   Check the VM network, workspace mount and tool versions
            image   Save a clipboard image in the workspace and copy its guest path

          Unrecognized arguments are passed to Claude. Use -- to force argument forwarding.
          Claude uses a separate persistent session for each shared working directory.
          In an attached host tmux pane, Ctrl-V imports and pastes a clipboard image.
          EOF
          }

          attach_claude() {
            if [ "''${1:-}" = "--" ]; then
              shift
            fi

            claude_command="exec claude"
            for argument in "$@"; do
              printf -v claude_command '%s %q' "$claude_command" "$argument"
            done

            workspace_names=(${
              lib.concatStringsSep " " (lib.mapAttrsToList (name: _: lib.escapeShellArg name) cfg.workspaces)
            })
            workspace_sources=(${
              lib.concatStringsSep " " (
                lib.mapAttrsToList (_: source: lib.escapeShellArg (toString source)) cfg.workspaces
              )
            })
            host_pwd=$(pwd -P)
            matched_root=
            guest_root=

            for i in "''${!workspace_names[@]}"; do
              host_root=$(realpath -e "''${workspace_sources[$i]}")
              case "$host_pwd" in
                "$host_root" | "$host_root"/*)
                  if (( ''${#host_root} > ''${#matched_root} )); then
                    matched_root=$host_root
                    guest_root="/workspaces/''${workspace_names[$i]}"
                  fi
                  ;;
              esac
            done

            if [ -z "$matched_root" ]; then
              echo "Directory is not shared with the Claude VM: $host_pwd" >&2
              exit 1
            fi

            relative=''${host_pwd#"$matched_root"}
            guest_pwd=$guest_root$relative
            session_name=$(printf '%s' "$guest_pwd" | sha256sum)
            session_name=claude-''${session_name:0:16}

            printf -v remote \
              'cd %q && exec env COLORTERM=truecolor tmux new-session -A -s %q %q' \
              "$guest_pwd" "$session_name" "$claude_command"

            if [ -n "''${TMUX:-}" ] && [ -n "''${TMUX_PANE:-}" ]; then
              tmux set-option -p -t "$TMUX_PANE" @claude_vm 1
            fi
          }

          command=''${1:-attach}
          if (( $# > 0 )); then
            shift
          fi

          case "$command" in
            shell) remote="cd /work && exec bash -l" ;;
            attach) attach_claude "$@" ;;
            check) remote="ip route; findmnt /work; claude --version; tmux -V" ;;
            image)
              paste_pane=
              if [ "''${1:-}" = "--paste" ]; then
                if (( $# != 2 )); then
                  echo "Usage: claude-vm image --paste <pane-id>" >&2
                  exit 2
                fi
                paste_pane=$2
              elif (( $# > 0 )); then
                echo "Usage: claude-vm image [--paste <pane-id>]" >&2
                exit 2
              fi

              mime=
              while IFS= read -r candidate; do
                case "$candidate" in
                  image/png | image/jpeg)
                    mime=$candidate
                    break
                    ;;
                esac
              done < <(wl-paste --list-types)

              if [ -z "$mime" ]; then
                echo "No PNG or JPEG image in the clipboard." >&2
                exit 1
              fi

              images=${cfg.storage.workspace}/.claude/images
              mkdir -p "$images"
              image=$(mktemp "$images/clipboard-XXXXXX.''${mime#image/}")
              wl-paste --type "$mime" > "$image"
              guest_path=/work/.claude/images/$(basename "$image")
              printf '%s' "$guest_path" | wl-copy
              if [ -n "$paste_pane" ]; then
                tmux set-buffer -b claude-image "$guest_path" \; \
                  paste-buffer -p -b claude-image -t "$paste_pane" \; \
                  delete-buffer -b claude-image
              else
                printf '%s\n' "$guest_path"
              fi
              exit
              ;;
            help | -h | --help)
              usage
              exit
              ;;
            --) attach_claude "$@" ;;
            *) attach_claude "$command" "$@" ;;
          esac

          if ! systemctl is-active --quiet ${vm}; then
            /run/wrappers/bin/sudo systemctl start ${vm}
          fi

          deadline=$((SECONDS + 60))

          until ssh-keyscan -T 2 -t ed25519 ${guest} >/dev/null 2>&1; do
            if (( SECONDS >= deadline )); then
              echo "Guest SSH unavailable. Check journalctl -u ${vm} -b" >&2
              exit 1
            fi

            sleep 1
          done

          exec ssh -t -a -x \
            -o ClearAllForwardings=yes \
            -o HostKeyAlias=claude-${config.networking.hostName} \
            -o ConnectTimeout=5 \
            developer@${guest} "$remote"
        '';

        derivationArgs.postInstall = ''
          mkdir -p $out/share/fish/vendor_completions.d
          cat > $out/share/fish/vendor_completions.d/claude-vm.fish <<'EOF'
          complete -c claude-vm -f -n __fish_use_subcommand -a attach -d 'Attach to Claude; pass arguments to a new session'
          complete -c claude-vm -f -n __fish_use_subcommand -a shell -d 'Open a login shell in the VM workspace'
          complete -c claude-vm -f -n __fish_use_subcommand -a check -d 'Check the VM and tool installation'
          complete -c claude-vm -f -n __fish_use_subcommand -a image -d 'Copy a clipboard image into the workspace'
          complete -c claude-vm -f -n __fish_use_subcommand -l help -d 'Show usage'
          complete -c claude-vm -f -n __fish_use_subcommand -s h -d 'Show usage'
          EOF
        '';
      };

    in
    {
      imports = [ inputs.microvm.nixosModules.host ];

      options.claudeVm = {
        enable = lib.mkEnableOption "the Claude Code microVM";
        resources = {
          memory = mkOption {
            description = "Guest memory in MiB.";
            type = types.ints.positive;
            default = 4096;
          };

          vcpu = mkOption {
            description = "Number of virtual CPUs.";
            type = types.ints.positive;
            default = 4;
          };

          diskSize = mkOption {
            description = "Initial persistent guest disk size in MiB.";
            type = types.ints.positive;
            default = 16384;
          };
        };

        storage.workspace = mkOption {
          description = "Host scratch directory shared with the guest at `/work`.";
          type = types.path;
          default = "/srv/claude";
        };

        workspaces = mkOption {
          description = "Host directories shared with the guest, keyed by workspace name.";
          type = types.attrsOf types.path;
          default = {
            dotfiles = "${owner.home}/dotfiles";
            projects = "${owner.home}/Projects";
          };
        };

        networking.nameservers = mkOption {
          description = "DNS resolvers used by the guest.";
          type = types.listOf types.str;
          default = [
            "1.1.1.1"
            "9.9.9.9"
          ];
        };

        autostart = mkOption {
          description = "Start the microVM automatically at boot.";
          type = types.bool;
          default = false;
        };
      };

      config = mkIf cfg.enable (
        lib.mkMerge [
          {
            assertions = [
              {
                assertion = config.pia.enable;
                message = "claudeVm requires PIA.";
              }
              {
                assertion =
                  owner.openssh.authorizedKeys.keyFiles != [ ] || owner.openssh.authorizedKeys.keys != [ ];
                message = "claudeVm requires at least one SSH public key.";
              }
              {
                assertion = lib.all (name: builtins.match "[A-Za-z0-9][A-Za-z0-9._-]*" name != null) (
                  lib.attrNames cfg.workspaces
                );
                message = "claudeVm workspace names must be valid path components.";
              }
            ];

            home-manager.users.${user}.programs.tmux.extraConfig = lib.mkAfter ''
              bind -n C-v if-shell -F '#{==:#{@claude_vm},1}' \
                'run-shell -b "claude-vm image --paste #{pane_id}"' \
                'send-keys C-v'
            '';

            environment = {
              systemPackages = [ client ];
              shellAliases.claude = "claude-vm";
            };

            systemd = {
              tmpfiles.settings."10-microvm"."${cfg.storage.workspace}".d = mkIf (!persisted) {
                user = mkForce user;
                group = mkForce group;
                mode = mkForce "0700";
              };

              services = {
                claude-network = {
                  description = "Configure Claude microVM networking";
                  requires = [
                    "microvm-tap-interfaces@claude.service"
                    "nftables.service"
                  ];

                  after = [
                    "microvm-tap-interfaces@claude.service"
                    "nftables.service"
                  ];

                  partOf = [ vm ];
                  before = [ vm ];
                  serviceConfig = {
                    Type = "oneshot";
                    RemainAfterExit = true;
                    ExecStopPost = removeRules;
                  };

                  script = ''
                    ${removeRules}
                    ${ip} rule add ${reject}
                    ${ip} rule add ${rule}
                    ${ip} address replace ${host}/30 dev ${tap}
                    ${ip} link set ${tap} mtu 1380 up
                  '';
                };

                "microvm@claude" = {
                  requires = [ network ];
                  wants = [ "pia-connect.service" ];
                  after = [
                    network
                    "pia-connect.service"
                  ];
                };
              };
            };

            boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
            networking = {
              networkmanager.unmanaged = [ "interface-name:${tap}" ];
              nftables = {
                enable = true;
                tables.claude-vm = {
                  family = "inet";
                  content = ''
                    chain input {
                      type filter hook input priority -10; policy accept;
                      iifname "${tap}" ip saddr ${guest} ip daddr ${host} tcp sport 22 ct state established accept
                      iifname "${tap}" counter drop
                    }

                    chain forward {
                      type filter hook forward priority -10; policy accept;
                      iifname "${tap}" ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 } counter drop
                      iifname "${tap}" oifname "${vpn}" ip saddr ${guest} counter accept
                      iifname "${tap}" counter drop
                      iifname "${vpn}" oifname "${tap}" ip daddr ${guest} ct state established,related accept
                      oifname "${tap}" counter drop
                    }

                    chain postrouting {
                      type nat hook postrouting priority srcnat; policy accept;
                      oifname "${vpn}" ip saddr ${guest} masquerade
                    }
                  '';
                };
              };

              firewall.extraForwardRules = mkIf config.networking.firewall.filterForward ''
                iifname "${tap}" oifname "${vpn}" ip saddr ${guest} accept
              '';
            };

            microvm.vms.claude = {
              inherit (cfg) autostart;

              config =
                { pkgs, ... }:
                {
                  imports = [ inputs.home-manager.nixosModules.home-manager ];

                  home-manager = {
                    useGlobalPkgs = true;
                    useUserPackages = true;
                    users.developer = {
                      imports = [ self.homeModules.claudeCode ];

                      home = {
                        username = "developer";
                        homeDirectory = "/var/lib/developer";
                        stateVersion = "26.05";
                      };
                    };
                  };

                  programs.tmux = {
                    enable = true;
                    terminal = "tmux-256color";
                    keyMode = "vi";
                    shortcut = "b";
                    secureSocket = true;
                    aggressiveResize = true;
                    baseIndex = 1;
                    historyLimit = 50000;
                    extraConfig = ''
                      set -sg escape-time 0
                      set -g mouse on
                      set -as terminal-features ",xterm-256color:RGB"
                      set -g extended-keys on
                      set -g status off
                      set -s set-clipboard external
                      set -g allow-passthrough off
                    '';
                  };

                  system.stateVersion = "26.05";
                  microvm = {
                    inherit (cfg.resources) vcpu;

                    hypervisor = "qemu";
                    mem = cfg.resources.memory;
                    interfaces = [
                      {
                        type = "tap";
                        id = tap;
                        mac = "02:00:00:5e:94:02";
                      }
                    ];

                    shares = [
                      {
                        proto = "virtiofs";
                        tag = "workspace";
                        source = cfg.storage.workspace;
                        mountPoint = "/work";
                      }
                    ]
                    ++ lib.mapAttrsToList (name: source: {
                      inherit source;
                      proto = "virtiofs";
                      tag = "workspace-${builtins.substring 0 16 (builtins.hashString "sha256" name)}";
                      mountPoint = "/workspaces/${name}";
                    }) cfg.workspaces;

                    volumes = [
                      {
                        image = "state.img";
                        mountPoint = "/var";
                        size = cfg.resources.diskSize;
                      }
                    ];
                  };

                  networking = {
                    useDHCP = false;
                    enableIPv6 = false;
                    usePredictableInterfaceNames = false;
                    interfaces.eth0 = {
                      mtu = 1380;
                      ipv4.addresses = [
                        {
                          address = guest;
                          prefixLength = 30;
                        }
                      ];
                    };

                    defaultGateway = {
                      address = host;
                      interface = "eth0";
                    };

                    inherit (cfg.networking) nameservers;
                  };

                  users = {
                    groups.developer.gid = config.users.groups.${group}.gid;
                    users.developer = {
                      inherit (owner) uid;

                      isNormalUser = true;
                      group = "developer";
                      home = "/var/lib/developer";
                      createHome = true;
                      openssh.authorizedKeys = {
                        inherit (owner.openssh.authorizedKeys) keys keyFiles;
                      };
                    };
                  };

                  fileSystems."/var".neededForBoot = true;
                  services.openssh = {
                    enable = true;
                    hostKeys = [
                      {
                        path = "/var/lib/ssh/ssh_host_ed25519_key";
                        type = "ed25519";
                      }
                    ];

                    settings = {
                      PermitRootLogin = "no";
                      PasswordAuthentication = false;
                      KbdInteractiveAuthentication = false;
                      DisableForwarding = true;
                      AllowUsers = [ "developer" ];
                    };
                  };

                  systemd.tmpfiles.rules = [ "d /var/lib/ssh 0755 root root -" ];

                  environment = {
                    enableAllTerminfo = true;
                    variables.DISABLE_AUTOUPDATER = "1";
                    systemPackages = with pkgs; [
                      git
                      ripgrep
                      fd
                      curl
                      jq
                      neovim
                      cargo
                      rustc
                      gcc
                      pkg-config
                    ];
                  };
                };
            };
          }

          (lib.optionalAttrs (options ? persistence) {
            persistence = {
              directories = [
                {
                  inherit user group;

                  directory = cfg.storage.workspace;
                  mode = "0700";
                }
              ];

              directoriesWithMode.${config.microvm.stateDir} = {
                mode = "0750";
                user = "microvm";
                group = "kvm";
              };
            };
          })
        ]
      );
    };
}
