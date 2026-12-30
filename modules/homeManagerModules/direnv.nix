{
  flake.homeModules.direnv =
    {
      lib,
      options,
      pkgs,
      ...
    }:
    {
      config = lib.mkMerge [
        {
          home.packages = [ pkgs.devenv ];

          programs.direnv = {
            enable = true;
            silent = true;
            nix-direnv.enable = true;

            # Hash $PWD to get a fully unique cache path for any given environment.
            stdlib =
              # sh
              ''
                : ''${XDG_CACHE_HOME:=$HOME/.cache}
                declare -A direnv_layout_dirs

                direnv_layout_dir() {
                  echo "''${direnv_layout_dirs[$PWD]:=$(
                    echo -n "$XDG_CACHE_HOME"/direnv/layouts/
                    echo -n "$PWD" | ${pkgs.perl}/bin/shasum | cut -d ' ' -f 1
                  )}"
                }
              '';
          };
        }

        (lib.optionalAttrs (options ? persistence) {
          persistence = {
            directories = [ ".local/share/direnv" ];

            # Rebuildable, so it goes to the cache tree rather than userdata.
            cache.directories = [ ".cache/direnv" ];
          };
        })
      ];
    };
}
