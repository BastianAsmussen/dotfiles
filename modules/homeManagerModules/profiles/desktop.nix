# GUI application set shared across desktop/laptop hosts.
{ self, ... }:
{
  flake.homeModules.desktop =
    {
      pkgs,
      lib,
      osConfig ? null,
      ...
    }:
    {
      imports = with self.homeModules; [
        alacritty
        firefox
        nixcord
        obsidian
        spicetify
        torBrowser
      ];

      programs.tor-browser.enable = true;

      # No river here, and the target still sets the renamed river option.
      stylix.targets.river.enable = false;

      # The native window, with its menu entry and icon: these hosts have a screen.
      prometheus.desktop = true;

      # Only supply NixOS-owned cursor when unset.
      home.pointerCursor = lib.mkIf (osConfig == null) {
        enable = true;
        package = pkgs.bibata-cursors;
        name = "Bibata-Modern-Ice";
        size = 32;
      };
    };
}
