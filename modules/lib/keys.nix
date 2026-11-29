{ lib, ... }:
{
  customLib.keys =
    let
      inherit (builtins) attrNames readDir filter;
      inherit (lib.strings) hasSuffix hasPrefix;

      # Create a full key set with all properties.
      makeKey = dir: name: rec {
        inherit name dir;

        fullPath = dir + "/${name}";

        isPublic = hasSuffix ".pub" name;
        isGpg = hasSuffix ".asc" name;
        isCert = hasSuffix ".crt" name;
        isSsh = (hasPrefix "ssh-" name) && isPublic;
        isAge = (hasPrefix "age-" name) && isPublic;
        isBuilder = (hasPrefix "builder-" name) && isPublic;
      };

      # Paths of a key list.
      paths = keys: map (k: k.fullPath) keys;

      # Create a collection with accessor properties.
      makeKeyCollection = dir: keys: rec {
        root = dir;
        all = keys;
        fullPaths = paths keys;

        # Type-based collections.
        publicKeys = filter (k: k.isPublic) keys;
        gpgKeys = filter (k: k.isGpg) keys;
        certKeys = filter (k: k.isCert) keys;
        sshKeys = filter (k: k.isSsh) keys;
        ageKeys = filter (k: k.isAge) keys;
        builderKeys = filter (k: k.isBuilder) keys;

        # Direct property access for paths.
        publicPaths = paths publicKeys;
        gpgPaths = paths gpgKeys;
        certPaths = paths certKeys;
        sshPaths = paths sshKeys;
        agePaths = paths ageKeys;
        builderPaths = paths builderKeys;
      };

      defaultDir = ../../keys;
    in
    rec {
      # Calls are treated as `load`, so `keys ./keys` == `keys.load ./keys`.
      __functor = self: self.load;

      # Main entry points.
      load =
        dir:
        let
          keyNames = attrNames (readDir dir);
          keySets = map (name: makeKey dir name) keyNames;
        in
        makeKeyCollection dir keySets;

      default = load defaultDir;

      # Filter SSH keys from a collection by filename.
      filterSshKeys = names: collection: filter (k: builtins.elem k.name names) collection.sshKeys;

      # Filter Age keys from a collection by filename.
      filterAgeKeys = names: collection: filter (k: builtins.elem k.name names) collection.ageKeys;

      # Full paths of SSH keys filtered by filename.
      selectSshPaths = names: collection: map (k: k.fullPath) (filterSshKeys names collection);

      # File contents of SSH keys filtered by filename.
      selectSshContents =
        names: collection: map (k: builtins.readFile k.fullPath) (filterSshKeys names collection);

      # Full paths of Age keys filtered by filename.
      selectAgePaths = names: collection: map (k: k.fullPath) (filterAgeKeys names collection);

      # File contents of Age keys filtered by filename.
      selectAgeContents =
        names: collection: map (k: builtins.readFile k.fullPath) (filterAgeKeys names collection);

      # Filter certificates from a collection by filename.
      filterCertKeys = names: collection: filter (k: builtins.elem k.name names) collection.certKeys;

      # Full paths of certificates filtered by filename.
      selectCertPaths = names: collection: map (k: k.fullPath) (filterCertKeys names collection);

      # Full path of a single certificate by filename (throws if not found).
      selectCertPath = name: collection: builtins.head (selectCertPaths [ name ] collection);
    };
}
