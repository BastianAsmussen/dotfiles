{ self, ... }:
{
  flake.homeModules.claudeCode =
    {
      pkgs,
      lib,
      ...
    }:
    let
      inherit (lib) getExe mapAttrs;

      autoCompactWindow = 400000;
    in
    {
      programs.claude-code = {
        enable = lib.mkDefault true;
        context = ./memory.md;
        skills = ./skills;
        agents = {
          audit = ./agents/audit.md;
          grep = ./agents/grep.md;
          search = ./agents/search.md;
        };

        settings = {
          model = "claude-sonnet-5-5";
          advisorModel = "claude-opus-5-5";
          effortLevel = "high";
          theme = "dark-ansi";
          timeFormat = "24-hour";

          autoCompactEnabled = true;
          autoModeDuringPlan = false;
          awaySummaryEnabled = false;
          enableWorkflows = true;
          promptSuggestionEnabled = false;
          remoteControlAtStartup = false;
          skipWorkflowUsageWarning = true;

          env = {
            CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
            CLAUDE_CODE_SCROLL_SPEED = "8";
            ENABLE_TOOL_SEARCH = "auto";
          };

          modelSettings = mapAttrs (_: model: { inherit autoCompactWindow; } // model) {
            "claude-mythos-5-2".effortLevel = "xhigh";
            "claude-opus-5-5".effortLevel = "xhigh";
            "claude-sonnet-5-5".effortLevel = "high";
            "claude-haiku-5-5" = { };
          };

          enabledPlugins = {
            "rust-analyzer-lsp@claude-plugins-official" = true;
            "typescript-lsp@claude-plugins-official" = true;
            "skill-creator@claude-plugins-official" = true;
            "frontend-design@claude-plugins-official" = true;
          };
        };

        lspServers = {
          rust = {
            command = "${getExe pkgs.rust-analyzer}";
            extensionToLanguage.".rs" = "rust";
          };

          go = {
            args = [ "serve" ];
            command = "${getExe pkgs.gopls}";
            extensionToLanguage.".go" = "go";
          };

          typescript = {
            args = [ "--stdio" ];
            command = "${getExe pkgs.typescript-language-server}";
            extensionToLanguage = {
              ".js" = "javascript";
              ".jsx" = "javascriptreact";
              ".ts" = "typescript";
              ".tsx" = "typescriptreact";
            };
          };
        };
      };
    };

  flake.homeModules.claudeCodeHost =
    {
      lib,
      options,
      osConfig ? null,
      ...
    }:
    {
      imports = [ self.homeModules.claudeCode ];

      config = lib.mkMerge [
        {
          programs.claude-code.enable = !(osConfig != null && (osConfig.claudeVm.enable or false));
        }

        (lib.optionalAttrs (options ? persistence) {
          persistence = {
            files = [ ".claude.json" ];
            directoriesWithMode.".claude" = "0700";
          };
        })
      ];
    };
}
