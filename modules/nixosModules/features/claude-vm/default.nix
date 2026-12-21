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
      inherit (lib.custom.units) mibToBytes;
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
      inherit (config.users.groups.${group}) gid;

      # Key comments name hosts and hardware tokens, which the guest has no use for.
      anonymousKeys =
        let
          strip = line: builtins.match "(.*(ssh|ecdsa)-[^ ]+ [A-Za-z0-9+/=]+).*" line;
          lines =
            owner.openssh.authorizedKeys.keys
            ++ lib.concatMap (
              file: lib.splitString "\n" (builtins.readFile file)
            ) owner.openssh.authorizedKeys.keyFiles;
        in
        map lib.head (lib.filter (key: key != null) (map strip lines));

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

      # The guest's modules shadow `config`.
      hostNix = config.nix.settings;

      # What commits already show publicly, and all the guest learns about the user.
      identity.user = {
        inherit (config.preferences.user) email;

        name = config.preferences.user.fullName;
      };

      confirm = pkgs.writeScriptBin "claude-vm-confirm" ''
        #!${pkgs.python3.interpreter} -I
        ${builtins.readFile ./scripts/confirm.py}
      '';

      client = pkgs.writeShellApplication {
        name = "claude-vm";
        runtimeInputs = with pkgs; [
          confirm
          git
          openssh
          systemd
          coreutils
          wl-clipboard
          tmux
        ];

        text = ''
          usage() {
            cat <<'EOF'
          Usage: claude-vm [attach|shell|check|confirm|image] [arguments]
                 claude-vm -- [Claude arguments...]

            attach  Attach to the persistent Claude session (default)
                    Arguments are used only when creating a session
            shell   Open a login shell in the VM workspace
            check   Check the VM network, workspace mount, services and tool versions
            confirm Review Claude's commits in this repository, then sign and push them
                    Takes the branch to push to (default: the current or default branch)
            image   Save a clipboard image in the workspace and copy its guest path

          Unrecognized arguments are passed to Claude. Use -- to force argument forwarding.
          Claude uses a separate persistent session for each shared working directory.
          In an attached host tmux pane, Ctrl-V imports and pastes a clipboard image.
          EOF
          }

          locate_guest_pwd() {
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
              host_root=$(realpath -e "''${workspace_sources[$i]}" 2>/dev/null) || continue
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
          }

          attach_claude() {
            if [ "''${1:-}" = "--" ]; then
              shift
            fi

            claude_command="exec claude"
            for argument in "$@"; do
              printf -v claude_command '%s %q' "$claude_command" "$argument"
            done

            locate_guest_pwd
            session_name=$(printf '%s' "$guest_pwd" | sha256sum)
            session_name=claude-''${session_name:0:16}

            printf -v remote \
              'cd %q && exec env COLORTERM=truecolor tmux new-session -A -s %q %q' \
              "$guest_pwd" "$session_name" "$claude_command"

            if [ -n "''${TMUX:-}" ] && [ -n "''${TMUX_PANE:-}" ]; then
              tmux set-option -p -t "$TMUX_PANE" @claude_vm 1
            fi
          }

          terminal=-t
          command=''${1:-attach}
          if (( $# > 0 )); then
            shift
          fi

          case "$command" in
            shell) remote="cd /work && exec bash -l" ;;
            attach) attach_claude "$@" ;;
            check) remote="ip route; findmnt /work; df -h /var /nix/.rw-store; systemctl --failed; claude --version; tmux -V; nix store info; direnv version" ;;
            confirm)
              locate_guest_pwd
              bundle=$(mktemp)
              trap 'rm -f "$bundle"' EXIT
              result=$(claude-vm-confirm "$bundle" "$@")
              read -r old new branch <<< "$result"
              printf -v remote 'cd %q && claude-vm-sync %q %q %q' "$guest_pwd" "$old" "$new" "$branch"
              terminal=-T
              exec < "$bundle"
              rm -f "$bundle"
              ;;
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

          until ssh-keyscan -T 2 -t ed25519 ${guest} </dev/null >/dev/null 2>&1; do
            if (( SECONDS >= deadline )); then
              echo "Guest SSH unavailable. Check journalctl -u ${vm} -b" >&2
              exit 1
            fi

            sleep 1
          done

          exec ssh "$terminal" -a -x \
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
          complete -c claude-vm -f -n __fish_use_subcommand -a confirm -d 'Review, sign and push the commits Claude made'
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
            default = 8192;
          };

          vcpu = mkOption {
            description = "Number of virtual CPUs.";
            type = types.ints.positive;
            default = 8;
          };

          diskSize = mkOption {
            description = "Initial persistent guest disk size in MiB.";
            type = types.ints.positive;
            default = 16384;
          };

          storeSize = mkOption {
            description = "Initial size in MiB of the sparse disk holding the guest's Nix store and database.";
            type = types.ints.positive;
            default = 40960;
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
                # A new persistence mount can hide directories created during activation.
                claude-vm-state = mkIf persisted {
                  description = "Prepare Claude VM state on persistent storage";
                  unitConfig.RequiresMountsFor = [ config.microvm.stateDir ];
                  serviceConfig = {
                    Type = "oneshot";
                    ExecStart = "${pkgs.systemd}/bin/systemd-tmpfiles --create --prefix=${config.microvm.stateDir}/claude";
                  };
                };

                install-microvm-claude = mkIf persisted {
                  requires = [ "claude-vm-state.service" ];
                  after = [ "claude-vm-state.service" ];
                };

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
                { config, pkgs, ... }:
                let
                  inherit (config.users.users.developer) home;

                  store = config.microvm.writableStoreOverlay;
                  loadEnv = pkgs.writeShellApplication {
                    name = "claude-vm-env";
                    text = builtins.readFile ./scripts/env.sh;
                    runtimeInputs = with pkgs; [
                      coreutils
                      direnv
                      util-linux
                    ];
                  };

                  sync = pkgs.writeShellApplication {
                    name = "claude-vm-sync";
                    text = builtins.readFile ./scripts/sync.sh;
                    runtimeInputs = with pkgs; [
                      git
                      jujutsu
                    ];
                  };
                in
                {
                  imports = [ inputs.home-manager.nixosModules.home-manager ];

                  home-manager = {
                    useGlobalPkgs = true;
                    useUserPackages = true;

                    # An unmanaged file in the way would otherwise fail the whole activation.
                    backupFileExtension = "hm-backup";
                    overwriteBackup = true;

                    users.developer = {
                      imports = [
                        self.homeModules.claudeCode
                        self.homeModules.direnv
                      ];

                      home = {
                        username = "developer";
                        homeDirectory = home;
                        stateVersion = "26.05";
                      };

                      programs = {
                        claude-code = {
                          # Lets `/model` and the like write to the settings between boots.
                          mutableSettings = true;
                          rules.environment = ./environment.md;

                          # Bash calls never reach a prompt, so direnv's shell hook does not run.
                          settings.hooks =
                            let
                              direnv = {
                                type = "command";
                                command = lib.getExe loadEnv;
                                statusMessage = "Loading the project environment";

                                timeout = 30;
                              };
                            in
                            {
                              SessionStart = [ { hooks = [ direnv ]; } ];
                              CwdChanged = [ { hooks = [ direnv ]; } ];
                            };
                        };

                        direnv.config.whitelist.prefix = [
                          "/work"
                          "/workspaces"
                        ];

                        # Commits stay unsigned until the user signs them with `claude-vm confirm`.
                        git = {
                          enable = true;
                          lfs.enable = true;
                          settings = {
                            inherit (identity) user;

                            init.defaultBranch = "master";
                            push.autoSetupRemote = true;

                            # GitHub goes over HTTPS with the token from `gh auth login`.
                            credential."https://github.com".helper = "!gh auth git-credential";
                            url."https://github.com/".insteadOf = [
                              "git@github.com:"
                              "ssh://git@github.com/"
                            ];
                          };
                        };

                        jujutsu = {
                          enable = true;
                          settings = {
                            inherit (identity) user;

                            ui = {
                              diff-formatter = ":git";
                              paginate = "never";
                            };

                            git.write-change-id-header = true;
                          };
                        };
                      };
                    };
                  };

                  nix = {
                    channel.enable = false;
                    registry.nixpkgs.flake = inputs.nixpkgs;
                    nixPath = [ "nixpkgs=flake:nixpkgs" ];
                    settings = {
                      inherit (hostNix) experimental-features;

                      connect-timeout = 5;
                      fallback = true;
                      keep-derivations = true;
                      keep-outputs = true;
                      warn-dirty = false;
                      min-free = mibToBytes 2048;
                      max-free = mibToBytes 8192;
                    };
                  };

                  programs = {
                    # Prebuilt binaries from npm, PyPI, rustup and the like.
                    nix-ld.enable = true;

                    tmux = {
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
                  };

                  virtualisation.podman = {
                    enable = true;
                    dockerCompat = true;
                  };

                  zramSwap.enable = true;

                  system.stateVersion = "26.05";
                  microvm = {
                    inherit (cfg.resources) vcpu;

                    # Hands memory the guest is not using back to the host.
                    balloon = true;
                    writableStoreOverlay = "/nix/.rw-store";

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
                      {
                        image = "nix-store.img";
                        mountPoint = store;
                        size = cfg.resources.storeSize;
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
                    groups.developer.gid = gid;
                    users.developer = {
                      inherit (owner) uid;

                      isNormalUser = true;
                      group = "developer";
                      home = "/var/lib/developer";
                      createHome = true;
                      openssh.authorizedKeys.keys = anonymousKeys;
                    };
                  };

                  fileSystems = {
                    # Freed blocks go back to the host: QEMU pauses the VM when the host's disk is full.
                    "/var" = {
                      neededForBoot = true;
                      options = [ "discard" ];
                    };

                    ${store}.options = [ "discard" ];

                    # The database has to outlive a reboot along with the paths it describes.
                    "/nix/var" = {
                      device = "${store}/var";
                      fsType = "none";
                      options = [ "bind" ];
                      depends = [ store ];
                      neededForBoot = true;
                    };

                    # The root is a tmpfs, too small for build trees.
                    "/tmp" = {
                      device = "/var/lib/tmp";
                      fsType = "none";
                      options = [ "bind" ];
                      depends = [ "/var" ];
                    };
                  };

                  boot.tmp.cleanOnBoot = true;
                  services = {
                    # Kill a runaway build before the VM starts thrashing, which looks like a freeze.
                    earlyoom = {
                      enable = true;
                      extraArgs = [
                        "--prefer"
                        "^(rustc|cc1|cc1plus|ld|ld\\..*|lld|mold|nix|node|lean)$"
                        "--avoid"
                        "^(claude|\\.claude-wrapped|tmux.*|sshd.*|systemd.*)$"
                      ];
                    };

                    fstrim.enable = true;
                    openssh = {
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
                  };

                  systemd = {
                    tmpfiles.rules = [ "d /var/lib/ssh 0755 root root -" ];
                    services = {
                      # An update of the VM replaces the read-only layer, which may take away paths
                      # that the persistent database still lists. Fetch those anew or forget them.
                      nix-store-repair = {
                        description = "Reconcile the Nix database with the store";
                        wantedBy = [ "multi-user.target" ];
                        wants = [ "network-online.target" ];
                        after = [
                          "network-online.target"
                          "nix-daemon.socket"
                        ];

                        serviceConfig.Type = "oneshot";
                        script = "${config.nix.package}/bin/nix-store --verify --repair";
                      };
                    };
                  };

                  environment = {
                    enableAllTerminfo = true;

                    # Set for the whole system, so that they hold even when the settings in the
                    # home directory are missing or changed.
                    variables = {
                      CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY = "1";
                      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
                      DISABLE_AUTOUPDATER = "1";
                      DISABLE_ERROR_REPORTING = "1";
                      DISABLE_FEEDBACK_COMMAND = "1";
                      DISABLE_TELEMETRY = "1";
                      DO_NOT_TRACK = "1";
                    };

                    systemPackages = with pkgs; [
                      sync
                      git
                      gh
                      ripgrep
                      fd
                      curl
                      jq
                      neovim
                      just
                      file
                      lsof
                      zip
                      unzip
                      sqlite
                      openssl
                      podman-compose
                      cargo
                      cargo-nextest
                      clippy
                      rustc
                      rustfmt
                      nodejs
                      pnpm
                      python3
                      uv
                      go
                      gcc
                      gdb
                      gnumake
                      cmake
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
