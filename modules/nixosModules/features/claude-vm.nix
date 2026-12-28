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
        ];

        text = ''
          case "''${1:-attach}" in
            shell) remote="cd /work && exec bash -l" ;;
            attach) remote="cd /work && exec tmux new-session -A -s claude claude" ;;
            check) remote="ip route; findmnt /work; claude --version" ;;
            *) echo "usage: claude-vm [attach|shell|check]" >&2; exit 2 ;;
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
          description = "Host directory shared with the guest.";
          type = types.path;
          default = "/srv/claude";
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
            ];

            environment = {
              systemPackages = [ client ];
              shellAliases.claude = "claude-vm attach";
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
                    ];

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

                  systemd.tmpfiles.rules = [
                    "d /var/lib/ssh 0755 root root -"
                  ];

                  environment = {
                    variables.DISABLE_AUTOUPDATER = "1";
                    systemPackages = with pkgs; [
                      git
                      ripgrep
                      fd
                      tmux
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
