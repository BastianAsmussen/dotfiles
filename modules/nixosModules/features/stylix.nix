{
  flake.nixosModules.stylix =
    {
      pkgs,
      lib,
      ...
    }:
    {
      stylix = {
        enable = true;
        base16Scheme = "${pkgs.base16-schemes}/share/themes/catppuccin-mocha.yaml";
        image = ../../../assets/wallpapers/tokyo.png;
        polarity = "dark";

        # Stylix 26.11 on the unstable channel: the mismatch is deliberate.
        enableReleaseChecks = false;

        cursor = {
          package = pkgs.bibata-cursors;
          name = "Bibata-Modern-Ice";
          size = 32;
        };

        fonts = {
          sizes = {
            applications = 12;
            terminal = 14;
            desktop = 10;
            popups = 10;
          };

          monospace = {
            package = pkgs.nerd-fonts.jetbrains-mono;
            name = "JetBrainsMono Nerd Font";
          };

          sansSerif = {
            package = pkgs.dejavu_fonts;
            name = "DejaVu Sans";
          };

          serif = {
            package = pkgs.dejavu_fonts;
            name = "DejaVu Serif";
          };

          emoji = {
            package = pkgs.noto-fonts-color-emoji;
            name = "Noto Color Emoji";
          };
        };

        targets = {
          qt.platform = lib.mkForce "qtct";
          regreet.enable = false;
        };
      };
    };
}
