{ inputs, ... }:
{
  flake.homeModules.claudeCode =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      inherit (lib) getExe mapAttrs;

      autoCompactWindow = 700000;

      jev-choose = pkgs.writeShellApplication {
        name = "jev-choose";
        runtimeInputs = with pkgs; [
          curl
          jq
        ];

        runtimeEnv.JEV_JQ_DIR = ./jev;
        text = builtins.readFile ./jev/choose.sh;
      };
    in
    {
      home.packages = [ jev-choose ];

      sops.secrets."jev/api-key".sopsFile = inputs.nix-secrets.sopsFiles."shared.yaml";

      programs.claude-code = {
        enable = true;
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
            CLAUDE_CODE_SCROLL_SPEED = "8";
            ENABLE_TOOL_SEARCH = "auto";
            JEV_API_KEY_FILE = config.sops.secrets."jev/api-key".path;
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

      persistence = {
        files = [ ".claude.json" ];
        directoriesWithMode.".claude" = "0700";
      };
    };
}
