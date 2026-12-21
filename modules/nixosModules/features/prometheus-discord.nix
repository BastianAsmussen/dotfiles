{ inputs, withSystem, ... }:
{
  # Prometheus-chan's Discord bot: one guild, every channel the bot can see, and a home channel
  # for autonomous speech, on the cheap model, with web and memory as her only tools. It only
  # dials out, so there is no vhost and no open port.
  flake.nixosModules.prometheusDiscord =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        mkEnableOption
        mkIf
        mkOption
        types
        ;

      cfg = config.prometheusDiscord;

      # A host that only runs closures built elsewhere gets the aarch64 binaries cross-compiled on
      # x86_64, as the Covenant and the datasource do, rather than built under emulation.
      cross = withSystem "x86_64-linux" (
        { pkgs, ... }:
        ((pkgs.pkgsCross.aarch64-multiplatform.extend inputs.prometheus.overlays.default).extend (
          _: prev: {
            # The harness wraps `whisper-cpp` onto its PATH, and whisper-cpp pulls SDL2 -> SDL3 -> ibus.
            # Nixpkgs' ibusMinimal (ibus with libOnly) lists `vala` only under `!libOnly` in buildInputs,
            # so the cross build fails at `VALAC ibus_engine_simple_vala.stamp` with "Package `ibus-1.0'
            # not found": Vala's .vapi database is never registered. Upstream fix for the same cross
            # failure is nixpkgs PR #418644; put vala back in buildInputs until the pin carries it.
            ibusMinimal = prev.ibusMinimal.overrideAttrs (old: {
              buildInputs = (old.buildInputs or [ ]) ++ [ prev.vala ];
            });
          }
        ))
      );
      aarch64 = pkgs.stdenv.hostPlatform.system == "aarch64-linux";
    in
    {
      # Absent from a `prometheus` input that predates the bot, so the host still evaluates (the
      # bot off) until the input is updated; enabling it before then fails on the missing options.
      imports = lib.optional (
        inputs.prometheus.nixosModules ? prometheus-discord
      ) inputs.prometheus.nixosModules.prometheus-discord;

      options.prometheusDiscord = {
        enable = mkEnableOption "Prometheus-chan's Discord bot";

        guildId = mkOption {
          type = types.ints.positive;
          description = "The Discord server she lives in (Developer Mode, right-click the server, Copy Server ID).";
        };

        channelId = mkOption {
          type = types.ints.positive;
          description = ''
            Her home channel. Autonomous speech and server notices go here; she chats in every
            channel the bot can see, answering outside home only when mentioned or replied to.
          '';
        };

        masterIds = mkOption {
          type = types.nonEmptyListOf types.ints.positive;
          description = "Discord user ids that are Master. A nickname proves nothing; only the id counts.";
        };

        companion = {
          checkIn = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "Cron expression for her public home-channel check-in; null schedules none.";
          };

          idleAfter = mkOption {
            type = types.str;
            default = "45m";
            description = "How long the home channel stays quiet before she may wake herself.";
          };

          quietFor = mkOption {
            type = types.str;
            default = "2m";
            description = "How long after the latest home-channel message she keeps quiet.";
          };

          cooldown = mkOption {
            type = types.str;
            default = "10m";
            description = "The least time between two wakes of one kind.";
          };

          activeHours = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "When she may speak unprompted, as `HH:MM-HH:MM`; null is always.";
          };

          dailyRice = mkOption {
            type = types.ints.positive;
            default = 20;
            description = "Rice (10 000 tokens) she may spend waking herself each day.";
          };

          perWakeRice = mkOption {
            type = types.ints.positive;
            default = 3;
            description = "Rice one wake may spend before it is stopped.";
          };

          fireLimit = mkOption {
            type = types.ints.positive;
            default = 12;
            description = "The most wakes of one kind per day.";
          };

          maxFailures = mkOption {
            type = types.ints.positive;
            default = 3;
            description = "Failed wakes in a row that switch her off until Master starts her.";
          };
        };

        management = {
          mode = mkOption {
            type = types.enum [
              "off"
              "dry-run"
              "apply"
            ];
            default = "dry-run";
            description = ''
              Whether Discord server management is off, rehearsing plans without writing
              (`dry-run`), or allowed to execute its approved boundary (`apply`). The invite
              permissions must cover what apply mode does.
            '';
          };

          managedCategoryIds = mkOption {
            type = types.listOf types.ints.positive;
            default = [ ];
            description = ''
              Category ids whose channels she may create, edit, move and clean up without asking.
              Empty means channel work still needs Master's approval.
            '';
          };

          allowCategoryCreate = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Whether a category whose name matches an allowed prefix may be created without
              asking. Channels inside it still need its id in `managedCategoryIds` to be automatic.
            '';
          };

          allowedNamePrefixes = mkOption {
            type = types.listOf types.str;
            default = [ "pc-" ];
            description = "Name prefixes that mark a channel she may create on her own.";
          };

          protectedChannelIds = mkOption {
            type = types.listOf types.ints.positive;
            default = [ ];
            description = ''
              Channels she may never change, move or delete. Her home channel is always protected
              in addition to this list.
            '';
          };

          roles = mkOption {
            type = types.bool;
            default = false;
            description = "Whether role changes may be proposed at all; each one still needs Master's approval.";
          };

          guildSettings = mkOption {
            type = types.bool;
            default = false;
            description = "Whether guild name and description changes may be proposed; each still needs approval.";
          };
        };

        gateway = {
          membersIntent = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Whether she reads GUILD_MEMBERS, so member joins, updates and leaves keep names and
              roles current. Also has to be switched on in the Discord Developer Portal (Bot,
              Privileged Gateway Intents).
            '';
          };

          presenceIntent = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Whether she reads GUILD_PRESENCES, so who is online and what they are doing is
              available when she looks someone up. Also has to be switched on in the Discord
              Developer Portal (Bot, Privileged Gateway Intents).
            '';
          };
        };

        journal = {
          enable = mkEnableOption "the channel journal, short notes of every text channel the bot can see";

          model = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              The small, cheap model that writes the notes, as `provider/id`; null leaves it to
              `rewrite_model`, then the harness's default model.
            '';
          };

          skipChannels = mkOption {
            type = types.listOf types.ints.positive;
            default = [ ];
            description = "Channels that are never journaled, by numeric channel id (staff channels, anything sensitive).";
          };
        };

        feelings = {
          notes = mkOption {
            type = types.bool;
            default = true;
            description = ''
              Whether she keeps a few short notes about each person (`relationships.json`) and is
              told them where that person is. False stops both writing and telling, and what is
              kept stays on disk until Master forgets it.
            '';
          };

          reflect = mkOption {
            type = types.bool;
            default = true;
            description = ''
              Whether, now and then, a small model reads a conversation's recent chat and updates
              how she feels about the people in it. False turns it off.
            '';
          };

          reflectModel = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              The model that reflects, as `provider/id`; null leaves it to `journal.model`, then
              the harness's `rewrite_model`, then its default.
            '';
          };
        };

        limits = {
          dailyTokens = mkOption {
            type = types.ints.positive;
            default = 3000000;
            description = ''
              Tokens every conversation may use in one UTC day before guests are left unanswered.
              Master is never limited by it.
            '';
          };
        };
      };

      config = mkIf cfg.enable {
        services.prometheus-discord = {
          enable = true;
          package = mkIf aarch64 cross.prometheus-discord;
          harnessPackage = mkIf aarch64 cross.prometheus;
          inherit (cfg)
            guildId
            channelId
            masterIds
            companion
            ;

          settings = {
            limits.daily_tokens = cfg.limits.dailyTokens;

            gateway = {
              members_intent = cfg.gateway.membersIntent;
              presence_intent = cfg.gateway.presenceIntent;
            };

            management = {
              inherit (cfg.management) mode roles;
              managed_category_ids = cfg.management.managedCategoryIds;
              allowed_name_prefixes = cfg.management.allowedNamePrefixes;
              allow_category_create = cfg.management.allowCategoryCreate;
              protected_channel_ids = cfg.management.protectedChannelIds;
              guild_settings = cfg.management.guildSettings;
            };
          }
          // lib.optionalAttrs cfg.journal.enable {
            journal = {
              skip_channels = cfg.journal.skipChannels;
            }
            // lib.optionalAttrs (cfg.journal.model != null) {
              inherit (cfg.journal) model;
            };
          }
          // {
            feelings = {
              inherit (cfg.feelings) notes reflect;
            }
            // lib.optionalAttrs (cfg.feelings.reflectModel != null) {
              reflect_model = cfg.feelings.reflectModel;
            };
          };

          tokenFile = config.sops.secrets."prometheus-discord/token".path;
          llm.keyFile = config.sops.secrets."prometheus-discord/llm-key".path;
          # systemd-resolved's stub, which `dns.nix` configures on this host.
          dnsAddresses = [ "127.0.0.53" ];
        };

        sops.secrets = {
          "prometheus-discord/token".restartUnits = [ "prometheus-discord.service" ];
          "prometheus-discord/llm-key".restartUnits = [ "prometheus-discord.service" ];
        };

        # Her conversations, memory and state: the root is a tmpfs.
        persistence.directories = [ "/var/lib/private/prometheus-discord" ];
      };
    };
}
