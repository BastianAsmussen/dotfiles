{
  flake.homeModules.bastian =
    { pkgs, ... }:
    {
      gpg = {
        enable = true;
        keyTrustMap = {
          "0xD92D668B77A29897-2026-06-08.asc" = "ultimate";
          "0x0FE5A355DBC92568-2024-08-09.asc" = "ultimate";
          "0x3B89704887DFEF65-2024-08-23.asc" = "full";
          "0x92F14DDD2A5C0902-2026-11-23.asc" = "full";
        };
      };

      persistence = {
        directories = [
          ".codex"
          ".config/Codex"
          ".cursor"
          ".opencode"
        ];

        # The unpacked bundled plugins are rebuilt on launch.
        cache.directories = [ ".cache/chatgpt" ];
      };

      home = {
        # Prepend setcap wrappers ahead of user profiles.
        sessionPath = [ "/run/wrappers/bin" ];

        packages = with pkgs; [
          absolute-episode
          anki
          bacon
          cabal-install
          calculator
          cargo-info
          chatgpt
          copy-file
          diesel-cli
          fselect
          go
          hyperfine
          jq
          jless
          just
          libreoffice-stable
          man-pages
          man-pages-posix
          manix
          mit
          mpv
          repo-cloner
          rusty-man
          signal-desktop
          sl
          teams-for-linux
          tlrc
          tokei
          wget
          xh
        ];
      };
    };
}
