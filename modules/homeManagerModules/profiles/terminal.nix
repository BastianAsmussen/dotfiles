# Terminal profile for desktop, laptop and phone hosts.
{ self, ... }:
{
  flake.homeModules.terminal = {
    imports = with self.homeModules; [
      bash
      bat
      btop
      claudeCodeHost
      direnv
      distrobox
      eza
      fastfetch
      fish
      fzf
      git
      gopass
      gpg
      jujutsu
      nixIndex
      nixvim
      ohMyPosh
      prometheus
      ripgrep
      tmux
      tmuxSessionizer
      tuxedo
      uv
      zoxide
    ];
  };
}
