{
  withSystem,
  inputs,
  lib,
  ...
}:
{
  flake.overlays = {
    # Bring our custom packages into scope.
    additions =
      _: prev:
      withSystem prev.stdenv.hostPlatform.system (
        { config, ... }:
        {
          inherit (config.packages)
            basalt-rtx40
            mit
            qbittorrent-webui-catppuccin
            absolute-episode
            calculator
            clone-project
            copy-file
            neovim
            neovim-minimal
            repo-cloner
            ;
        }
        # x86_64-only: the NVIDIA driver source is not available elsewhere.
        // lib.optionalAttrs (prev.stdenv.hostPlatform.system == "x86_64-linux") {
          inherit (config.packages)
            gpu-unlock
            gpu-unlock-firmware
            ;
        }
      );

    # Version-pinned, hash-locked Firefox addons (`pkgs.firefox-addons.*`).
    firefox-addons = inputs.firefox-addons.overlays.default;

    # User-defined overlays.
    modifications = _: prev: {
      bottles = prev.bottles.override {
        removeWarningPopup = true;
      };

      # Make gopass's PROG global so completion functions can read it.
      gopass = prev.gopass.overrideAttrs (old: {
        postPatch =
          (old.postPatch or "")
          +
          # fish
          ''
            substituteInPlace fish.completion \
              --replace-fail "set PROG 'gopass'" "set -g PROG 'gopass'"
          '';
      });
    };

    # Convenient access to the nixpkgs stable branch.
    stable-packages = _: prev: {
      stable = withSystem prev.stdenv.hostPlatform.system (
        import inputs.nixpkgs-stable {
          config.allowUnfree = true;
        }
      );
    };
  };
}
